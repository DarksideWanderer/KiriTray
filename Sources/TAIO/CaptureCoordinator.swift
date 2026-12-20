import AppKit
import AVFoundation
import ScreenCaptureKit
import Carbon
import SwiftUI

enum RecordingFileFormat: String, CaseIterable, Identifiable {
    case mp4, mov, hevc, gif
    static var gifAvailable: Bool { ffmpeg != nil }
    static var ffmpeg: String? {
        ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
            .map { "\($0)/ffmpeg" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    var id: String { rawValue }
    var title: String {
        switch self {
        case .mp4: "MP4 / H.264"
        case .mov: "MOV / H.264"
        case .hevc: "MOV / HEVC"
        case .gif: L10n.tr("gif.requires.ffmpeg")
        }
    }
}

enum RecordingResolution: String, CaseIterable, Identifiable {
    case original, fullHD, hd
    var id: String { rawValue }
    var title: String { switch self { case .original: L10n.tr("original"); case .fullHD: L10n.tr("up.to.1080p"); case .hd: L10n.tr("up.to.720p") } }
    func pixels(_ size: CGSize) -> CGSize {
        var ratio: CGFloat = 1
        if self != .original {
            let major: CGFloat = self == .hd ? 1_280 : 1_920
            let minor: CGFloat = self == .hd ? 720 : 1_080
            ratio = min(1, major / max(1, size.width, size.height), minor / max(1, min(size.width, size.height)))
        }
        return CGSize(width: max(2, Int(size.width * ratio) / 2 * 2), height: max(2, Int(size.height * ratio) / 2 * 2))
    }
}

@MainActor
final class CaptureCoordinator: NSObject, ObservableObject, SCRecordingOutputDelegate, SCStreamDelegate {
    private(set) lazy var screenshots = ScreenshotStore()
    let screenshotSaveLocation = ScreenshotSaveLocation()
    var onLongCaptureStateChange: ((Bool) -> Void)?
    @Published private(set) var busy = false
    @Published private(set) var recording = false
    @Published private(set) var startedAt: Date?
    @Published private(set) var lastRecording: URL?
    @Published private(set) var exportingGIF = false
    private var gifTask: Task<Void, Never>?
    private var gifGeneration = 0
    @Published private(set) var isLongCapturing = false
    private(set) var permissionIssue: PermissionID?
    @Published var errorMessage: String? {
        didSet { if errorMessage == nil { permissionIssue = nil } }
    }
    private let receipt = CaptureReceipt()
    @Published var screenshotShowsCursor = UserDefaults.standard.bool(forKey: "TAIO.capture.cursor") { didSet { UserDefaults.standard.set(screenshotShowsCursor, forKey: "TAIO.capture.cursor") } }
    @Published var selectionCrosshair = UserDefaults.standard.object(forKey: "TAIO.capture.crosshair") as? Bool ?? true { didSet { UserDefaults.standard.set(selectionCrosshair, forKey: "TAIO.capture.crosshair") } }
    @Published var selectionHints = UserDefaults.standard.object(forKey: "TAIO.capture.hints") as? Bool ?? true { didSet { UserDefaults.standard.set(selectionHints, forKey: "TAIO.capture.hints") } }
    @Published var systemAudio = true
    @Published var microphone = false
    @Published var frameRate = 30
    @Published var delaySeconds = 0
    @Published var recordingDelay = 0
    @Published var recordingDuration = 0
    @Published private(set) var recordingDeadline: Date?
    private let stopSchedule = RecordingStopSchedule()
    @Published var reuseLastRegion = false
    @Published private(set) var hasLastRegion = false
    @Published var recordingFormat: RecordingFileFormat = .mp4
    @Published var recordingResolution: RecordingResolution = .original
    @Published var recordingShowsCursor = true
    @Published var shortcutStatus = ""
    @Published var shortcutPreset = UserDefaults.standard.integer(forKey: "captureShortcutPreset")
    private let selection = CaptureSelection()
    private var stream: SCStream?
    private var output: SCRecordingOutput?
    private var pendingURL: URL?
    private var recordingFormatAtStart: RecordingFileFormat = .mp4
    private var hotkeys: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private var lastRegion: CGRect?
    private var countdownPanel: NSPanel?
    private var longSession: LongCaptureSession?
    private var captureTask: Task<Void, Never>?
    private var recordingPanel: NSPanel?
    private var countdownEscapeMonitor: Any?
    private var localCountdownEscapeMonitor: Any?
    private let lastRegionKey = "TAIO.Capture.lastRegion"

    private var recordingFolder: URL?

    override convenience init() {
        self.init(registerHotkeys: true)
    }

    init(registerHotkeys: Bool, recordingFolder: URL? = nil) {
        super.init()
        self.recordingFolder = recordingFolder
        guard registerHotkeys else { return }
        if let values = UserDefaults.standard.array(forKey: lastRegionKey) as? [Double], values.count == 4 {
            lastRegion = CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
            hasLastRegion = true
        }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard result == noErr else { return result }
            guard id.signature == 0x5441494F else { return OSStatus(eventNotHandledErr) }
            let coordinator = Unmanaged<CaptureCoordinator>.fromOpaque(context).takeUnretainedValue()
            let screenshot = id.id == 1
            if Thread.isMainThread {
                MainActor.assumeIsolated { coordinator.handleShortcut(screenshot: screenshot) }
            } else {
                Task { @MainActor in coordinator.handleShortcut(screenshot: screenshot) }
            }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        registerShortcuts()
    }

    var shortcutDescription: String { shortcutPreset == 0 ? L10n.tr("a.capture.r.record.stop") : L10n.tr("2.capture.5.record.stop") }

    func registerShortcuts() {
        hotkeys.forEach { UnregisterEventHotKey($0) }; hotkeys.removeAll()
        UserDefaults.standard.set(shortcutPreset, forKey: "captureShortcutPreset")
        let keys = shortcutPreset == 0 ? [kVK_ANSI_A, kVK_ANSI_R] : [kVK_ANSI_2, kVK_ANSI_5]
        let modifiers = shortcutPreset == 0 ? UInt32(controlKey | optionKey) : UInt32(cmdKey | shiftKey)
        for (index, key) in keys.enumerated() {
            var reference: EventHotKeyRef?
            let result = RegisterEventHotKey(UInt32(key), modifiers, EventHotKeyID(signature: 0x5441494F, id: UInt32(index+1)), GetApplicationEventTarget(), 0, &reference)
            guard result == noErr, let reference else {
                hotkeys.forEach { UnregisterEventHotKey($0) }; hotkeys.removeAll()
                shortcutStatus = L10n.tr("shortcut.in.use.choose.another.combination", "\(result)")
                return
            }
            hotkeys.append(reference)
        }
        shortcutStatus = L10n.tr("global.shortcuts.enabled")
    }

    func toggleRecording() { if recording { stop() } else { begin(record: true) } }

    func cancelPendingCapture() {
        guard !recording else { return }
        selection.cancel()
        captureTask?.cancel()
        longSession?.cancel()
    }

    func cancelLongCapture() { longSession?.cancel() }

    private func handleShortcut(screenshot: Bool) {
        if screenshot { begin(record: false, fromShortcut: true) }
        else { toggleRecording() }
    }

    func begin(record: Bool, fromShortcut: Bool = false) {
        guard !busy, !recording else { return }
        permissionIssue = nil
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            permissionIssue = .screenRecording
            errorMessage = L10n.tr("allow.taio.under.system.settings.privacy.security.screen")
            return
        }
        receipt.dismiss()
        let immediate = fromShortcut && !record && delaySeconds == 0 && !screenshotShowsCursor
            ? FrozenCapture.requestImmediate() : nil
        busy = true
        let previous = reuseLastRegion ? lastRegion : nil
        if record, let previous, previous.width > 4, previous.height > 4 {
            recordSelection(CaptureTarget(rect: previous, windowID: nil))
            return
        }
        captureTask = Task {
            do {
                // For stills the countdown precedes the freeze. Recording keeps
                // its live selector and starts its countdown after confirmation.
                if !record, delaySeconds > 0 { try await showCountdown(seconds: delaySeconds) }
                try Task.checkCancellation()
                let frozen: FrozenCapture?
                if record { frozen = nil }
                else if let early = try await immediate?.result() { frozen = early }
                else { frozen = try await FrozenCapture.take(showsCursor: screenshotShowsCursor) }
                try Task.checkCancellation()
                captureTask = nil
                if let frozen, let previous, previous.width > 4, previous.height > 4 {
                    saveFrozen(frozen, target: CaptureTarget(rect: previous, windowID: nil), windows: [])
                    return
                }
                selection.begin(frozen: frozen, options: record ? self : nil, crosshair: selectionCrosshair, hints: selectionHints) { [weak self] target, windows in
                    guard let self else { return }
                    guard let target else { self.busy = false; return }
                    if target.windowID == nil && target.windowIDs.isEmpty { self.rememberRegion(target.rect) }
                    switch target.action {
                    case .longScreenshot:
                        self.isLongCapturing = true
                        self.startLongCapture(target)
                    case .recording:
                        self.recordSelection(target)
                    case .copy, .save:
                        guard let frozen else { self.busy = false; return }
                        self.saveFrozen(frozen, target: target, windows: windows)
                    }
                }
            } catch {
                if !(error is CancellationError) { errorMessage = error.localizedDescription }
                busy = false
                captureTask = nil
            }
        }
    }

    private func saveFrozen(_ frozen: FrozenCapture, target: CaptureTarget, windows: [CGRect]) {
        captureTask = Task {
            defer { busy = false; captureTask = nil }
            do {
                let image = try await BackgroundWork.run { try frozen.crop(target.rect, windows: windows) }
                try Task.checkCancellation()
                let url = try await screenshots.finish(image, saving: target.action == .save, directory: screenshotSaveLocation.destination)
                receipt.show(saved: url)
            } catch is CancellationError { }
            catch {
                errorMessage = error.localizedDescription
                receipt.show(error: error.localizedDescription)
            }
        }
    }

    func clearLastRegion() {
        lastRegion = nil
        hasLastRegion = false
        UserDefaults.standard.removeObject(forKey: lastRegionKey)
    }

    func recordSelection(_ target: CaptureTarget) {
        guard !recording, captureTask == nil else { return }
        busy = true
        captureTask = Task {
            do {
                // Wait for the selection windows to leave the compositor before sampling.
                try await Task.sleep(for: .milliseconds(150))
                if recordingDelay > 0 { try await showCountdown(seconds: recordingDelay) }
                try Task.checkCancellation()
                let (filter, configuration) = try await captureConfiguration(target, isRecording: true)
                try Task.checkCancellation()
                try await start(filter: filter, configuration: configuration)
            } catch is CancellationError {
                // A cancelled countdown must not capture or start recording.
            } catch {
                errorMessage = error.localizedDescription
                receipt.show(error: error.localizedDescription)
            }
            busy = false
            captureTask = nil
        }
    }

    private func rememberRegion(_ rect: CGRect) {
        lastRegion = rect
        hasLastRegion = true
        UserDefaults.standard.set([rect.minX, rect.minY, rect.width, rect.height], forKey: lastRegionKey)
    }

    private func showCountdown(seconds: Int) async throws {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 156, height: 156),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let label = NSTextField(labelWithString: "\(seconds)")
        label.alignment = .center
        label.font = .systemFont(ofSize: 78, weight: .bold)
        label.textColor = .white
        label.wantsLayer = true
        label.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        label.layer?.cornerRadius = 32
        label.layer?.borderWidth = 1
        label.layer?.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
        panel.contentView = label
        panel.center()
        countdownPanel = panel
        panel.orderFrontRegardless()

        countdownEscapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { Task { @MainActor in self?.cancelPendingCapture() } }
        }
        localCountdownEscapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { self?.cancelPendingCapture(); return nil }
            return event
        }
        defer {
            panel.orderOut(nil)
            countdownPanel = nil
            if let countdownEscapeMonitor { NSEvent.removeMonitor(countdownEscapeMonitor) }
            if let localCountdownEscapeMonitor { NSEvent.removeMonitor(localCountdownEscapeMonitor) }
            countdownEscapeMonitor = nil; localCountdownEscapeMonitor = nil
        }
        for remaining in stride(from: seconds, through: 1, by: -1) {
            label.stringValue = "\(remaining)"
            try await Task.sleep(for: .seconds(1))
        }
    }

    private func captureConfiguration(_ target: CaptureTarget, isRecording: Bool = false) async throws -> (SCContentFilter, SCStreamConfiguration) {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let config = SCStreamConfiguration()
        let filter: SCContentFilter
        if let id = target.windowID {
            guard let window = content.windows.first(where: { $0.windowID == id }) else { throw CaptureError.message(L10n.tr("window.closed.select.again")) }
            filter = SCContentFilter(desktopIndependentWindow: window)
        } else {
            guard let display = content.displays.max(by: { $0.frame.intersection(target.rect).area < $1.frame.intersection(target.rect).area }), display.frame.intersects(target.rect) else {
                throw CaptureError.message(L10n.tr("display.for.selection.unavailable"))
            }
            let excluded = content.windows.filter { window in
                window.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier ||
                    (!isRecording && LongCaptureSource.isDisplayFilter(
                        layer: Int(window.windowLayer), bounds: window.frame, display: display.frame,
                        bundleID: window.owningApplication?.bundleIdentifier))
            }
            filter = SCContentFilter(display: display, excludingWindows: excluded)
            config.sourceRect = target.rect.intersection(display.frame).offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        }
        let scale = CGFloat(filter.pointPixelScale)
        let size = (isRecording ? recordingResolution : .original)
            .pixels(CGSize(width: target.rect.width * scale, height: target.rect.height * scale))
        config.width = Int(size.width)
        config.height = Int(size.height)
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(frameRate))
        config.showsCursor = isRecording ? recordingShowsCursor : true
        return (filter, config)
    }

    private func startLongCapture(_ target: CaptureTarget) {
        onLongCaptureStateChange?(true)
        var configuration: (SCContentFilter, SCStreamConfiguration)?
        let session = LongCaptureSession(target: target, saveLocation: screenshotSaveLocation, captureFrame: { [weak self] in
            guard let self else { throw CancellationError() }
            if configuration == nil {
                configuration = try await self.captureConfiguration(CaptureTarget(rect: target.rect, windowID: nil))
                configuration?.1.showsCursor = false
            }
            guard let (filter, config) = configuration else { throw CancellationError() }
            do {
                return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            } catch {
                // A stale display/filter must not poison a retry in the same selection.
                configuration = nil
                throw error
            }
        }, completion: { [weak self] image, url in
            guard let self else { return }
            if let image {
                self.screenshots.acceptInMemory(image, savedURL: url, copied: url == nil)
                self.receipt.show(saved: url)
            }
            self.longSession = nil
            self.isLongCapturing = false; self.busy = false
            self.onLongCaptureStateChange?(false)
        })
        longSession = session
        session.start()
    }

    // Serialize conversions without holding the recording session open.
    private func queueGIF(_ source: URL) {
        let previous = gifTask
        gifGeneration += 1
        let generation = gifGeneration
        let initial = FileSnapshot(source)
        exportingGIF = true
        gifTask = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            defer {
                if self.gifGeneration == generation {
                    self.gifTask = nil
                    self.exportingGIF = false
                }
            }
            do {
                let destination = try await Self.convertToGIF(source, original: initial)
                if self.lastRecording == source { self.lastRecording = destination }
            } catch {
                self.errorMessage = L10n.tr("gif.export.failed.original.mov.kept", "\(error.localizedDescription)")
            }
        }
    }

    nonisolated static func convertToGIF(_ source: URL, original: FileSnapshot?) async throws -> URL {
        guard let original, original.singleFile, original == FileSnapshot(source) else {
            throw CaptureError.message(L10n.tr("recording.moved.or.changed"))
        }
        guard let ffmpeg = RecordingFileFormat.ffmpeg else {
            throw CaptureError.message(L10n.tr("install.ffmpeg.first"))
        }
        let destination = source.deletingPathExtension().appendingPathExtension("gif")
        let partial = source.deletingLastPathComponent().appending(path: ".TAIO-\(UUID()).gif")
        defer { try? FileManager.default.removeItem(at: partial) }
        let (status, message) = try await ProcessOutputDrain.run(ffmpeg, arguments: [
            "-nostdin", "-loglevel", "error", "-n", "-i", source.path, "-vf", "fps=15,scale=iw:ih:flags=lanczos", partial.path
        ])
        guard status == 0 else { throw CaptureError.message(message) }
        try FileManager.default.moveItem(at: partial, to: destination)
        if original == FileSnapshot(source) { try? FileManager.default.removeItem(at: source) }
        return destination
    }

    private func start(filter: SCContentFilter, configuration: SCStreamConfiguration) async throws {
        if microphone {
            let status = AVCaptureDevice.authorizationStatus(for: .audio)
            let allowed = status == .notDetermined ? await AVCaptureDevice.requestAccess(for: .audio) : status == .authorized
            guard allowed else {
                permissionIssue = .microphone
                throw CaptureError.message(L10n.tr("disable.the.microphone.or.grant.access.in.system"))
            }
        }
        try Task.checkCancellation()
        configuration.capturesAudio = systemAudio
        configuration.captureMicrophone = microphone
        configuration.excludesCurrentProcessAudio = true
        let folder = recordingFolder ?? AppIdentity.mediaFolder(in: FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0])
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let isGIF = recordingFormat == .gif
        let extensionName = recordingFormat == .mp4 ? "mp4" : "mov"
        let url = folder.appending(path: "Recording-\(UUID().uuidString).\(extensionName)")
        let settings = SCRecordingOutputConfiguration()
        settings.outputURL = url
        settings.videoCodecType = recordingFormat == .hevc ? .hevc : .h264
        settings.outputFileType = recordingFormat == .mp4 ? .mp4 : .mov
        let output = SCRecordingOutput(configuration: settings, delegate: self)
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addRecordingOutput(output)
        self.stream = stream; self.output = output; pendingURL = url; recordingFormatAtStart = isGIF ? .gif : recordingFormat
        do {
            try await stream.startCapture()
            guard self.stream === stream, self.output === output else { return }
            recording = true; startedAt = Date()
            recordingDeadline = recordingDuration > 0 ? startedAt?.addingTimeInterval(Double(recordingDuration)) : nil
            stopSchedule.arm(seconds: recordingDuration) { [weak self, weak output] in
                guard let self, let output, self.output === output else { return }
                self.stop()
            }
            showRecordingControls()
        }
        catch { self.stream = nil; self.output = nil; pendingURL = nil; throw error }
    }

    private func showRecordingControls() {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 250, height: 54),
                            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.contentView = NSHostingView(rootView: RecordingControls(capture: self))
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - 125, y: screen.visibleFrame.minY + 24))
        }
        recordingPanel = panel
        panel.orderFrontRegardless()
    }

    func stop() {
        guard let stream, !busy else { return }
        stopSchedule.cancel()
        recordingDeadline = nil
        busy = true
        Task {
            do { try await stream.stopCapture() }
            catch {
                guard self.stream === stream else { return }
                busy = false
                errorMessage = error.localizedDescription
                receipt.show(error: L10n.tr("could.not.stop.retry") + error.localizedDescription)
            }
        }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in
            guard self.output === recordingOutput else { return }
            self.stopSchedule.cancel()
            self.recordingDeadline = nil
            self.recordingPanel?.orderOut(nil)
            self.recordingPanel = nil
            let source = self.pendingURL
            self.pendingURL = nil; self.output = nil; self.stream = nil
            self.recording = false; self.busy = false; self.startedAt = nil
            self.lastRecording = source
            if self.recordingFormatAtStart == .gif, let source { self.queueGIF(source) }
        }
    }
    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        Task { @MainActor in
            guard self.output === recordingOutput else { return }
            self.fail(error)
        }
    }
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            guard self.stream === stream else { return }
            self.fail(error)
        }
    }
    private func fail(_ error: Error) {
        stopSchedule.cancel()
        recordingDeadline = nil
        receipt.show(error: error.localizedDescription)
        recordingPanel?.orderOut(nil)
        recordingPanel = nil
        errorMessage = error.localizedDescription; recording = false; busy = false; startedAt = nil
        stream = nil; output = nil; pendingURL = nil
    }
}

enum CaptureError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case let .message(value) = self { return value }; return nil }
}
private extension CGRect { var area: CGFloat { isNull ? 0 : width * height } }

private struct RecordingControls: View {
    @ObservedObject var capture: CaptureCoordinator
    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(.red).frame(width: 8, height: 8)
            if let end = capture.recordingDeadline {
                (Text(L10n.tr("remaining")) + Text(" ") + Text(end, style: .timer)).monospacedDigit()
            } else if let start = capture.startedAt { Text(start, style: .timer).monospacedDigit() }
            Spacer()
            Button(capture.busy ? L10n.tr("saving") : L10n.tr("stop.recording")) { capture.stop() }
                .disabled(capture.busy)
                .accessibilityIdentifier("capture.stopRecording")
        }
        .padding(12)
        .frame(width: 250, height: 54)
    }
}
