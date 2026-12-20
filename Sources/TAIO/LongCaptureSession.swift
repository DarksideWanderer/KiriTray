import AppKit
import OSLog
import SwiftUI

/// Wheel units are input, never an assumed number of image rows. Compare
/// accepted pixel deltas with the viewport in pixels (also works at 2x).
struct LongScrollFeedback {
    private(set) var step: Int32
    private let ceiling: Int32
    private(set) var stillAttempts = 0

    init(height: CGFloat) {
        step = Int32(min(32, max(4, (height * 0.05).rounded())))
        ceiling = Int32(min(220, max(4, (height * 0.35).rounded())))
    }

    mutating func moved(pixels: Int, viewport: Int) {
        guard pixels > 0, viewport > 0 else { return }
        stillAttempts = 0
        let target = Double(viewport) * 0.19
        let ratio = target / Double(pixels)
        // Be quick to brake and slow to accelerate after a short/partial move.
        let factor = ratio < 0.85 ? ratio : min(1.65, 0.55 + 0.45 * ratio)
        step = min(ceiling, max(1, Int32((Double(step) * factor).rounded())))
    }

    mutating func stationary() -> Bool {
        stillAttempts += 1
        return stillAttempts >= 2
    }
}

/// A step is issued only by the capture consumer, after the previous
/// viewport was accepted. No global timer and no scrollbar/AX traversal.
enum LongCaptureWheel {
    static let marker: Int64 = 0x5441494F5343524C

    static func event(for source: LongCaptureSource, point: CGPoint, step: Int32) -> CGEvent? {
        guard (1...220).contains(step), let window = source.windowID, source.pid > 0, source.bounds?.contains(point) == true,
              let wheel = CGEvent(scrollWheelEvent2Source: CGEventSource(stateID: .privateState),
                                  units: .pixel, wheelCount: 1, wheel1: -step, wheel2: 0, wheel3: 0) else { return nil }
        wheel.location = point
        wheel.flags = []
        wheel.setIntegerValueField(.eventSourceUserData, value: marker)
        wheel.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(source.pid))
        wheel.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window))
        wheel.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window))
        return wheel
    }
}

@MainActor
final class LongCaptureSession: ObservableObject {
    private static let log = Logger(subsystem: "com.darkside.TAIO", category: "long-capture")
    @Published private(set) var paused = false
    @Published private(set) var automatic = false
    @Published private(set) var exporting = false
    @Published private(set) var ready = false
    @Published private(set) var canSample = true
    var canRetrySetup: Bool { !ready && !canSample && !closed }
    @Published private(set) var status = L10n.tr("preparing.scrolling.capture")
    @Published private(set) var dimensions = ""
    @Published private(set) var sourceApplication = ""
    @Published private(set) var warning: String?
    let saveLocation: ScreenshotSaveLocation
    private let target: CaptureTarget
    private let sourceAt: (CGPoint) -> LongCaptureSource?
    private let captureFrame: () async throws -> CGImage
    private let completion: (CGImage?, URL?) -> Void
    private var buffer: LongScreenshotBuffer?
    private var panel: NSPanel?
    private var monitor: Any?
    private var task: Task<Void, Never>?
    private var closed = false
    private var source: LongCaptureSource?
    private let requests = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private var wheelMonitor: Any?
    private var lastWheel = 0.0
    private var hiddenWindows: [NSWindow] = []
    private let mask = LongCaptureMask()
    private var samplingRevision = 0

    init(target: CaptureTarget, saveLocation: ScreenshotSaveLocation,
         sourceAt: @escaping (CGPoint) -> LongCaptureSource? = LongCaptureSource.at,
         captureFrame: @escaping () async throws -> CGImage, completion: @escaping (CGImage?, URL?) -> Void) {
        self.target = target; self.saveLocation = saveLocation
        self.sourceAt = sourceAt
        self.captureFrame = captureFrame; self.completion = completion
    }

    func start() {
        guard panel == nil, !closed else { return }
        hiddenWindows = NSApp.windows.filter {
            $0.isVisible && ["main", "settings"].contains($0.identifier?.rawValue ?? "")
        }
        hiddenWindows.forEach { $0.orderOut(nil) }
        mask.show(region: target.rect)
        showPanel()
        wheelMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.scrollWheel, .leftMouseDragged, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self, self.ready, let cg = event.cgEvent,
                  cg.getIntegerValueField(.eventSourceUserData) != LongCaptureWheel.marker else { return }
            if self.automatic { self.stopAutomatic(L10n.tr("manual.scrolling.enabled")) }
            if (event.type == .scrollWheel || event.type == .leftMouseDragged), self.target.rect.contains(cg.location) {
                self.requestSample()
            }
        }
        beginSampling()
    }

    // A failed first frame can be retried in place. Keep the selection,
    // event monitor and any already identified window across attempts.
    func beginSampling() {
        guard !closed, !ready, task == nil else { return }
        paused = false
        canSample = true
        warning = nil
        status = L10n.tr("preparing.scrolling.capture")
        task = Task { await run() }
    }

    private var center: CGPoint { CGPoint(x: target.rect.midX, y: target.rect.midY) }

    private func run() async {
        do {
            try await Task.sleep(for: .milliseconds(180))
            let cocoaRegion = CaptureGeometry.quartzRect(target.rect, primaryHeight: NSScreen.screens.first?.frame.height ?? 0)
            guard NSScreen.screens.contains(where: { $0.frame.contains(cocoaRegion) }) else {
                throw CaptureError.message(L10n.tr("select.an.area.on.a.single.display"))
            }
            let selectedID = target.windowID ?? target.windowIDs.first
            guard target.windowIDs.count <= 1, let candidate = sourceAt(center),
                  let id = candidate.windowID, selectedID == nil || id == selectedID,
                  source?.matches(candidate) != false else {
                throw CaptureError.message(L10n.tr("scroll.target.unavailable"))
            }
            source = candidate
            sourceApplication = NSRunningApplication(processIdentifier: candidate.pid)?.localizedName ?? L10n.tr("target.app")
            let first = try await captureFrame()
            try Task.checkCancellation()
            guard sourceIsCurrent() else { throw CaptureError.message(L10n.tr("scroll.target.unavailable")) }
            let buffer = try LongScreenshotBuffer(first: first)
            self.buffer = buffer
            let width = first.width
            ready = true
            dimensions = L10n.tr("1.frame", "\(width)", "\(first.height)")
            status = Self.manualHint

            if wheelMonitor == nil { status = L10n.tr("manual.scrolling.unavailable.auto.scroll.or.export.a") }
            var lastAppend = 0.0
            for await _ in requests.stream {
                let revision = samplingRevision
                if automatic {
                    try await scrollAutomatically(buffer: buffer, width: width, viewport: first.height, revision: revision)
                    continue
                }
                repeat {
                    try await Task.sleep(for: .milliseconds(80))
                    guard let sample = await sampleFrame(revision: revision) else { break }
                    let (result, height, frames) = await buffer.append(sample)
                    if result == .appended { dimensions = L10n.tr("frames", "\(width)", "\(height)", "\(frames)") }
                    guard isSampling(revision) else { break }
                    switch result {
                    case .appended:
                        lastAppend = ProcessInfo.processInfo.systemUptime
                        warning = nil
                        status = L10n.tr("stitched.scroll.down.or.export")
                    case .unchanged:
                        if warning != nil {
                            warning = nil
                            status = Self.manualHint
                        } else if lastWheel > lastAppend + 0.45, ProcessInfo.processInfo.systemUptime - lastWheel > 0.22 {
                            let message = frames == 1 ? L10n.tr("no.scroll.detected.move.the.pointer.or.export") : L10n.tr("no.movement.page.may.have.ended")
                            if status != message { status = message }
                        }
                    case .mismatch:
                        if warning == nil {
                            warning = L10n.tr("no.overlap.scroll.back.to.the.previous.screen")
                            Self.logMismatch(await buffer.measurement, frames: frames, step: 0, advanced: 0)
                        }
                    case .limit:
                        pause(L10n.tr("size.limit.reached.copy.or.save.now"))
                        canSample = false
                    }
                } while isSampling(revision) && ProcessInfo.processInfo.systemUptime - lastWheel < 0.42
            }
        } catch {
            guard !closed, !Task.isCancelled else { return }
            task = nil
            pause(error.localizedDescription)
            warning = status
            canSample = false
        }
    }

    func toggleAutomatic() {
        guard ready, canSample, !closed, !exporting else { return }
        if automatic {
            stopAutomatic(L10n.tr("auto.scroll.stopped.scroll.manually.or.export"))
            requestSample()
            return
        }
        guard CGPreflightPostEventAccess() else {
            warning = L10n.tr("allow.accessibility.for.auto.scroll.or.scroll.manually")
            return
        }
        guard sourceIsCurrent() else { pause(L10n.tr("window.covered.or.moved.restore.its.position.to")); return }
        samplingRevision += 1
        paused = false
        automatic = true
        warning = nil
        status = L10n.tr("auto.scrolling.scroll.manually.to.take.over")
        requests.continuation.yield(())
    }

    private func stopAutomatic(_ message: String) {
        automatic = false
        samplingRevision += 1
        status = message
    }

    private static func logMismatch(_ measurement: LongCaptureMeasurement, frames: Int, step: Int32, advanced: Int) {
        guard let reason = measurement.mismatch else { return }
        log.notice("Mismatch reason=\(reason.rawValue, privacy: .public) frames=\(frames) wheel=\(step) advanced=\(advanced) span=\(measurement.motionSpan) delta=\(measurement.delta)")
    }

    private func scrollAutomatically(buffer: LongScreenshotBuffer, width: Int, viewport: Int, revision: Int) async throws {
        guard let source else { return }
        var feedback = LongScrollFeedback(height: target.rect.height)
        var acceptedHeight = await buffer.height
        // On retry, do not send another wheel event until the current viewport
        // is aligned with the last accepted frame. Otherwise the gap can grow.
        if await buffer.measurement.mismatch != nil {
            guard let frame = await sampleFrame(revision: revision) else { return }
            let (result, height, frames) = await buffer.append(frame)
            guard automatic, isSampling(revision) else { return }
            switch result {
            case .mismatch:
                stopAutomatic(L10n.tr("auto.scroll.stopped"))
                warning = L10n.tr("movement.uncertain.clear.portion.kept.scroll.back.one")
                return
            case .limit:
                pause(L10n.tr("size.limit.reached.copy.or.save.now"))
                canSample = false
                return
            case .appended:
                acceptedHeight = height
                dimensions = L10n.tr("frames", "\(width)", "\(height)", "\(frames)")
            case .unchanged: break
            }
        }
        while automatic && isSampling(revision) {
            try await Task.sleep(for: .milliseconds(85))
            guard automatic, isSampling(revision) else { return }
            guard NSEvent.pressedMouseButtons == 0,
                  CGEventSource.flagsState(.hidSystemState).intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty else {
                stopAutomatic(L10n.tr("release.mouse.buttons.and.modifiers.before.auto.scroll"))
                return
            }
            guard CGPreflightPostEventAccess(),
                  let wheel = LongCaptureWheel.event(for: source, point: center, step: feedback.step) else {
                stopAutomatic(L10n.tr("cannot.scroll.check.accessibility.or.scroll.manually"))
                return
            }
            // AppKit routes scrollWheel by the window under the event location.
            // Direct PID delivery can drop the wheel before it reaches a view.
            // Do a final hit check immediately before posting, with no await.
            let cocoaPoint = CGPoint(x: center.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - center.y)
            guard panel?.frame.contains(cocoaPoint) != true, sourceIsCurrent() else {
                pause(L10n.tr("move.controls.or.windows.away.from.the.selection"))
                return
            }
            lastWheel = ProcessInfo.processInfo.systemUptime
            wheel.post(tap: .cgSessionEventTap)

            // One command in flight. Follow a smooth scroll through its
            // intermediate positions. Never issue another wheel on a mismatch.
            let startHeight = acceptedHeight
            var misses = 0
            for attempt in 0..<10 {
                let wait = attempt == 0 ? 92 : (acceptedHeight == startHeight ? 155 : 90)
                try await Task.sleep(for: .milliseconds(wait))
                guard automatic, isSampling(revision) else { return }
                guard let frame = await sampleFrame(revision: revision) else { return }
                let (result, height, frames) = await buffer.append(frame, advancedThisStep: acceptedHeight - startHeight)
                if result == .appended { dimensions = L10n.tr("frames", "\(width)", "\(height)", "\(frames)") }
                guard automatic, isSampling(revision) else { return }
                switch result {
                case .appended:
                    acceptedHeight = height
                    misses = 0
                    if attempt == 9 {
                        stopAutomatic(L10n.tr("page.still.moving.auto.scroll.paused.resume.later"))
                        requestSample()
                        return
                    }
                    continue
                case .unchanged:
                    if acceptedHeight > startHeight {
                        let measurement = await buffer.measurement
                        guard automatic, isSampling(revision) else { return }
                        if measurement.delta < 0 {
                            Self.log.info("Settled frames=\(frames) wheel=\(feedback.step) advanced=\(acceptedHeight - startHeight) delta=\(measurement.delta)")
                        }
                        feedback.moved(pixels: acceptedHeight - startHeight, viewport: viewport)
                    } else {
                        if attempt < 2 { continue }
                        if feedback.stationary() {
                            stopAutomatic(frames == 1
                                ? L10n.tr("no.scroll.at.center.scroll.manually.or.export")
                                : L10n.tr("possible.end.of.page.copy.or.save"))
                            return
                        }
                    }
                case .mismatch:
                    misses += 1
                    if misses < 3 && attempt < 9 { continue }
                    stopAutomatic(L10n.tr("auto.scroll.stopped"))
                    warning = L10n.tr("movement.uncertain.clear.portion.kept.scroll.back.one")
                    Self.logMismatch(await buffer.measurement, frames: frames, step: feedback.step, advanced: acceptedHeight - startHeight)
                    return
                case .limit:
                    pause(L10n.tr("size.limit.reached.copy.or.save.now"))
                    canSample = false
                    return
                }
                break
            }
        }
    }

    private func sourceIsCurrent() -> Bool {
        guard let source, let current = sourceAt(center) else { return false }
        return source.matches(current)
    }

    private func sampleFrame(revision: Int) async -> CGImage? {
        guard isSampling(revision) else { return nil }
        func pauseForObstruction() {
            pause(automatic ? L10n.tr("window.covered.or.moved.auto.scroll.stopped")
                            : L10n.tr("window.covered.or.moved.restore.its.position.to"))
        }
        guard sourceIsCurrent() else { pauseForObstruction(); return nil }
        do {
            let frame = try await captureFrame()
            guard isSampling(revision) else { return nil }
            guard sourceIsCurrent() else { pauseForObstruction(); return nil }
            return frame
        } catch {
            // Keep the consumer alive so Resume can continue with the same buffer.
            guard isSampling(revision) else { return nil }
            pause(L10n.tr("scroll.frame.failed"))
            warning = status
            return nil
        }
    }

    private func requestSample() {
        guard ready, !closed, !paused, !exporting, canSample else { return }
        lastWheel = ProcessInfo.processInfo.systemUptime
        requests.continuation.yield(())
    }

    private func isSampling(_ revision: Int) -> Bool {
        !Task.isCancelled && !closed && !paused && !exporting && revision == samplingRevision
    }

    private static let manualHint = L10n.tr("unfrozen.scroll.down.or.choose.auto.scroll")

    private func pause(_ message: String) {
        automatic = false
        samplingRevision += 1
        paused = true
        warning = nil
        status = message
    }

    func togglePause() {
        guard ready, canSample, !exporting else { return }
        if paused {
            paused = false
            warning = nil
            status = Self.manualHint
            requestSample()
        } else { pause(L10n.tr("paused.resume.or.export")) }
    }

    func chooseDirectory() {
        guard ready, !closed, !exporting else { return }
        pause(L10n.tr("capture.paused"))
        saveLocation.chooseDirectory()
        warning = saveLocation.errorMessage
        status = L10n.tr("capture.paused.resume.or.finish.exporting")
        panel?.makeKey()
    }

    func handle(_ action: ScreenshotKeyAction) {
        switch action { case .copy: finish(save: false); case .save: finish(save: true); case .cancel: cancel() }
    }

    private func finish(save: Bool) {
        guard ready, !exporting, let buffer, !closed else { return }
        let flush = !paused && canSample && ProcessInfo.processInfo.systemUptime - lastWheel < 0.65
        automatic = false; paused = true; samplingRevision += 1
        guard !save || saveLocation.destination != nil else {
            warning = ScreenshotExport.missingDirectoryMessage
            status = L10n.tr("not.saved.capture.retained")
            return
        }
        let directory = saveLocation.destination
        exporting = true; warning = nil; status = save ? L10n.tr("saving") : L10n.tr("copying")
        Task {
            do {
                // A fast click on Copy can beat the last event-driven sample.
                if flush, sourceIsCurrent(), let final = try? await captureFrame(), sourceIsCurrent() {
                    _ = await buffer.append(final)
                }
                let (image, png) = try await buffer.output()
                let url = try await ScreenshotExport.deliver(png, saving: save, directory: directory, prefix: "LongScreenshot")
                close(); completion(image, url)
            } catch {
                exporting = false; warning = error.localizedDescription
                status = L10n.tr("export.failed.capture.retained.retry")
            }
        }
    }

    func cancel() {
        guard !exporting, !closed else { return }
        close(); completion(nil, nil)
    }
    private func close() {
        automatic = false; closed = true; requests.continuation.finish()
        task?.cancel(); task = nil
        if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }; wheelMonitor = nil
        if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil
        panel?.orderOut(nil); panel?.contentView = nil; panel?.close(); panel = nil
        mask.close()
        hiddenWindows.forEach { $0.orderFront(nil) }; hiddenWindows.removeAll()
    }
    private func showPanel() {
        let cocoaRect = CaptureGeometry.quartzRect(target.rect, primaryHeight: NSScreen.screens.first?.frame.height ?? 0)
        let screen = NSScreen.screens.max {
            let a = $0.frame.intersection(cocoaRect), b = $1.frame.intersection(cocoaRect)
            return max(0, a.width) * max(0, a.height) < max(0, b.width) * max(0, b.height)
        } ?? NSScreen.main
        let bounds = screen?.visibleFrame ?? cocoaRect
        let width = min(624, bounds.width - 24), height: CGFloat = 138
        let y = cocoaRect.minY - height - 10 >= bounds.minY ? cocoaRect.minY - height - 10
            : (cocoaRect.maxY + height + 10 <= bounds.maxY ? cocoaRect.maxY + 10 : bounds.minY + 12)
        let frame = CGRect(x: max(bounds.minX + 12, min(cocoaRect.midX - width / 2, bounds.maxX - width - 12)), y: y, width: width, height: height)
        let window = NSPanel(contentRect: frame, styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true
        window.title = L10n.tr("taio.scrolling.capture"); window.setAccessibilityIdentifier("capture.longSession")
        window.level = .floating; window.hidesOnDeactivate = false; window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isMovableByWindowBackground = true
        window.contentView = NSHostingView(rootView: LongCaptureControls(session: self, location: saveLocation))
        panel = window
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak window] event in
            guard let self, event.window === window,
                  let action = ScreenshotKeyAction.action(keyCode: event.keyCode, repeating: event.isARepeat, modifiers: event.modifierFlags) else { return event }
            self.handle(action)
            return nil
        }
        window.makeKeyAndOrderFront(nil)
    }
}

struct LongCaptureControls: View {
    @ObservedObject var session: LongCaptureSession
    @ObservedObject var location: ScreenshotSaveLocation

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Image(systemName: "arrow.up.and.down.square").foregroundStyle(Color.accentColor)
                Text(L10n.tr("scroll")).font(.headline)
                Text(session.sourceApplication).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Text(session.dimensions).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Text(session.warning ?? session.status)
                .font(.callout).foregroundStyle(session.warning == nil ? Color.secondary : .orange)
                .lineLimit(2).minimumScaleFactor(0.9).frame(height: 38, alignment: .leading)
            HStack(spacing: 8) {
                Button(session.automatic ? L10n.tr("stop.scroll") : L10n.tr("auto.scroll"),
                       systemImage: session.automatic ? "stop.circle" : "arrow.down.circle") { session.toggleAutomatic() }
                    .accessibilityIdentifier("capture.autoScroll")
                    .disabled(!session.ready || !session.canSample)
                    .help(L10n.tr("send.scroll.events.to.the.center.click.again"))
                if session.canRetrySetup {
                    Button(L10n.tr("retry"), systemImage: "arrow.clockwise") { session.beginSampling() }
                        .accessibilityIdentifier("capture.retryLongScreenshot")
                } else {
                    Button(session.paused ? L10n.tr("resume") : L10n.tr("pause"), systemImage: session.paused ? "play" : "pause") { session.togglePause() }
                        .disabled(!session.ready || !session.canSample)
                }
                Button(L10n.tr("folder"), systemImage: "folder") { session.chooseDirectory() }
                    .labelStyle(.iconOnly)
                    .disabled(!session.ready)
                    .help(location.destination?.path ?? L10n.tr("choose.screenshot.folder"))
                Spacer()
                Button(L10n.tr("cancel")) { session.cancel() }.help(L10n.tr("cancel.capture.esc"))
                Button(L10n.tr("save"), systemImage: "square.and.arrow.down") { session.handle(.save) }
                    .disabled(!session.ready).help(L10n.tr("save.capture.space"))
                Button(L10n.tr("copy"), systemImage: "doc.on.doc") { session.handle(.copy) }
                    .buttonStyle(.borderedProminent).disabled(!session.ready).help(L10n.tr("copy.capture.enter"))
            }.disabled(session.exporting)
        }.padding(14).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
