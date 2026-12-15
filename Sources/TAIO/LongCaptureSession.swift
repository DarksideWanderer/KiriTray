import AppKit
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
    @Published private(set) var paused = false
    @Published private(set) var automatic = false
    @Published private(set) var exporting = false
    @Published private(set) var ready = false
    @Published private(set) var canSample = true
    @Published private(set) var status = "正在准备长截图…"
    @Published private(set) var dimensions = ""
    @Published private(set) var sourceApplication = ""
    @Published private(set) var warning: String?
    let saveLocation: ScreenshotSaveLocation
    private let target: CaptureTarget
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
         captureFrame: @escaping () async throws -> CGImage, completion: @escaping (CGImage?, URL?) -> Void) {
        self.target = target; self.saveLocation = saveLocation
        self.captureFrame = captureFrame; self.completion = completion
    }

    func start() {
        hiddenWindows = NSApp.windows.filter {
            $0.isVisible && ["main", "settings"].contains($0.identifier?.rawValue ?? "")
        }
        hiddenWindows.forEach { $0.orderOut(nil) }
        mask.show(region: target.rect)
        showPanel()
        task = Task { await run() }
    }

    private var center: CGPoint { CGPoint(x: target.rect.midX, y: target.rect.midY) }

    private func run() async {
        do {
            try await Task.sleep(for: .milliseconds(180))
            let cocoaRegion = CaptureGeometry.quartzRect(target.rect, primaryHeight: NSScreen.screens.first?.frame.height ?? 0)
            guard NSScreen.screens.contains(where: { $0.frame.contains(cocoaRegion) }) else {
                throw CaptureError.message("长截图区域须完整位于一块显示器内，请重新选择区域。")
            }
            guard let source = LongCaptureSource.at(center),
                  target.windowID == nil || source.windowID == target.windowID else {
                throw CaptureError.message("请将目标窗口置于前台，并让选区中心落在滚动内容上。")
            }
            sourceApplication = NSRunningApplication(processIdentifier: source.pid)?.localizedName ?? "选区应用"
            self.source = source
            let first = try await captureFrame()
            try Task.checkCancellation()
            let buffer = try LongScreenshotBuffer(first: first)
            self.buffer = buffer
            let width = first.width
            ready = true
            dimensions = "\(width) × \(first.height) · 1 帧"
            status = Self.manualHint

            wheelMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.scrollWheel, .leftMouseDragged, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                guard let self, let cg = event.cgEvent,
                      cg.getIntegerValueField(.eventSourceUserData) != LongCaptureWheel.marker else { return }
                if self.automatic { self.stopAutomatic("已切换到手动滚动") }
                if (event.type == .scrollWheel || event.type == .leftMouseDragged), self.target.rect.contains(cg.location) {
                    self.requestSample()
                }
            }
            if wheelMonitor == nil { status = "未能监听手动滚动，可点自动滚动或导出单张。" }
            var lastAppend = 0.0
            for await _ in requests.stream {
                let revision = samplingRevision
                if automatic {
                    try await scrollAutomatically(buffer: buffer, width: width, viewport: first.height, revision: revision)
                    continue
                }
                repeat {
                    try await Task.sleep(for: .milliseconds(80))
                    guard isSampling(revision) else { break }
                    guard sourceIsCurrent() else {
                        pause("目标窗口被遮挡或已移动，请恢复原位置后继续。")
                        break
                    }
                    let sample = try await captureFrame()
                    guard isSampling(revision) else { break }
                    guard sourceIsCurrent() else {
                        pause("目标窗口被遮挡或已移动，请恢复原位置后继续。")
                        break
                    }
                    let (result, height, frames) = await buffer.append(sample)
                    if result == .appended { dimensions = "\(width) × \(height) · \(frames) 帧" }
                    guard isSampling(revision) else { break }
                    switch result {
                    case .appended:
                        lastAppend = ProcessInfo.processInfo.systemUptime
                        warning = nil
                        status = "已拼接，继续向下滚动或直接导出"
                    case .unchanged:
                        if warning != nil {
                            warning = nil
                            status = Self.manualHint
                        } else if lastWheel > lastAppend + 0.45, ProcessInfo.processInfo.systemUptime - lastWheel > 0.22 {
                            let message = frames == 1 ? "未检测到滚动，可调整鼠标位置或导出单张。" : "内容没有继续移动，可能已到页尾。"
                            if status != message { status = message }
                        }
                    case .mismatch:
                        if warning == nil { warning = "未找到重叠内容。请向上滚回上一屏附近，再缓慢向下滚动。" }
                    case .limit:
                        pause("已达到尺寸上限，请复制或保存当前结果。")
                        canSample = false
                    }
                } while isSampling(revision) && ProcessInfo.processInfo.systemUptime - lastWheel < 0.42
            }
        } catch is CancellationError { }
        catch {
            guard !closed else { return }
            pause(buffer == nil ? "准备失败，可取消后重试" : "采集已停止，已有结果仍可复制或保存")
            warning = error.localizedDescription
            canSample = false
        }
    }

    func toggleAutomatic() {
        guard ready, canSample, !closed, !exporting else { return }
        if automatic {
            stopAutomatic("已停止自动滚动，可手动滚动或导出")
            requestSample()
            return
        }
        guard CGPreflightPostEventAccess() else {
            warning = "自动滚动需要辅助功能权限。请在系统设置中允许 TAIO，或直接手动滚动。"
            return
        }
        guard sourceIsCurrent() else { pause("目标窗口被遮挡或已移动，请恢复原位置后继续。"); return }
        samplingRevision += 1
        paused = false
        automatic = true
        warning = nil
        status = "正在自动滚动，手动滚动可接管"
        requests.continuation.yield(())
    }

    private func stopAutomatic(_ message: String) {
        automatic = false
        samplingRevision += 1
        status = message
    }

    private func scrollAutomatically(buffer: LongScreenshotBuffer, width: Int, viewport: Int, revision: Int) async throws {
        guard let source else { return }
        var feedback = LongScrollFeedback(height: target.rect.height)
        var acceptedHeight = await buffer.height
        while automatic && isSampling(revision) {
            try await Task.sleep(for: .milliseconds(85))
            guard automatic, isSampling(revision) else { return }
            guard NSEvent.pressedMouseButtons == 0,
                  CGEventSource.flagsState(.hidSystemState).intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty else {
                stopAutomatic("请松开鼠标和修饰键后再点自动滚动，或直接手动滚动")
                return
            }
            guard CGPreflightPostEventAccess(),
                  let wheel = LongCaptureWheel.event(for: source, point: center, step: feedback.step) else {
                stopAutomatic("无法发送滚轮事件，请检查辅助功能权限或手动滚动。")
                return
            }
            // AppKit routes scrollWheel by the window under the event location.
            // Direct PID delivery can drop the wheel before it reaches a view.
            // Do a final hit check immediately before posting, with no await.
            let cocoaPoint = CGPoint(x: center.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - center.y)
            guard panel?.frame.contains(cocoaPoint) != true, sourceIsCurrent() else {
                pause("选区中心被遮挡，请移开控制条或其他窗口后继续。")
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
                guard sourceIsCurrent() else { pause("窗口被遮挡或移动，已停止自动滚动。"); return }
                let frame = try await captureFrame()
                guard automatic, isSampling(revision) else { return }
                guard sourceIsCurrent() else { pause("窗口被遮挡或移动，已停止自动滚动。"); return }
                let (result, height, frames) = await buffer.append(frame)
                if result == .appended { dimensions = "\(width) × \(height) · \(frames) 帧" }
                guard automatic, isSampling(revision) else { return }
                switch result {
                case .appended:
                    acceptedHeight = height
                    misses = 0
                    if attempt == 9 {
                        stopAutomatic("页面仍在移动，已停止自动滚动。可稍后继续。")
                        requestSample()
                        return
                    }
                    continue
                case .unchanged:
                    if acceptedHeight > startHeight {
                        feedback.moved(pixels: acceptedHeight - startHeight, viewport: viewport)
                    } else {
                        if attempt < 2 { continue }
                        if feedback.stationary() {
                            stopAutomatic(frames == 1
                                ? "选区中心没有滚动，请尝试手动滚动或导出单张。"
                                : "内容已停止移动，可能已到页尾。可以复制或保存。")
                            return
                        }
                    }
                case .mismatch:
                    misses += 1
                    if misses < 3 && attempt < 9 { continue }
                    stopAutomatic("已停止自动滚动")
                    warning = "未能确认页面位移。已保留清晰部分，请手动回到上一段再继续。"
                    return
                case .limit:
                    pause("已达到尺寸上限，请复制或保存当前结果。")
                    canSample = false
                    return
                }
                break
            }
        }
    }

    private func sourceIsCurrent() -> Bool {
        guard let source, let current = LongCaptureSource.at(center) else { return false }
        return source.matches(current)
    }

    private func requestSample() {
        guard ready, !closed, !paused, !exporting, canSample else { return }
        lastWheel = ProcessInfo.processInfo.systemUptime
        requests.continuation.yield(())
    }

    private func isSampling(_ revision: Int) -> Bool {
        !Task.isCancelled && !closed && !paused && !exporting && revision == samplingRevision
    }

    private static let manualHint = "画面已解冻，可手动向下滚动或点“自动滚动”"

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
        } else { pause("已暂停，可以继续或导出") }
    }

    func chooseDirectory() {
        guard ready, !closed, !exporting else { return }
        pause("采集已暂停")
        saveLocation.chooseDirectory()
        warning = saveLocation.errorMessage
        status = "采集已暂停，选择继续采集或完成输出"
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
            status = "未保存，长截图仍保留"
            return
        }
        let directory = saveLocation.destination
        exporting = true; warning = nil; status = save ? "正在保存…" : "正在复制…"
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
                status = "输出失败，长截图仍保留，可重试"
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
        let width = min(532, bounds.width - 24), height: CGFloat = 124
        let y = cocoaRect.minY - height - 10 >= bounds.minY ? cocoaRect.minY - height - 10
            : (cocoaRect.maxY + height + 10 <= bounds.maxY ? cocoaRect.maxY + 10 : bounds.minY + 12)
        let frame = CGRect(x: max(bounds.minX + 12, min(cocoaRect.midX - width / 2, bounds.maxX - width - 12)), y: y, width: width, height: height)
        let window = NSPanel(contentRect: frame, styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true
        window.title = "TAIO 长截图"; window.setAccessibilityIdentifier("capture.longSession")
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
                Text("长截图").font(.headline)
                Text(session.sourceApplication).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Text(session.dimensions).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Text(session.warning ?? session.status)
                .font(.callout).foregroundStyle(session.warning == nil ? Color.secondary : .orange)
                .lineLimit(2).frame(height: 30, alignment: .leading)
            HStack(spacing: 8) {
                Button(session.automatic ? "停止滚动" : "自动滚动",
                       systemImage: session.automatic ? "stop.circle" : "arrow.down.circle") { session.toggleAutomatic() }
                    .accessibilityIdentifier("capture.autoScroll")
                    .disabled(!session.ready || !session.canSample)
                    .help("向选区中心发送滚轮事件，再次点击停止")
                Button(session.paused ? "继续" : "暂停", systemImage: session.paused ? "play" : "pause") { session.togglePause() }
                    .disabled(!session.ready || !session.canSample)
                Button("目录", systemImage: "folder") { session.chooseDirectory() }
                    .disabled(!session.ready)
                    .help(location.destination?.path ?? "选择截图保存目录")
                Spacer()
                Button("取消") { session.cancel() }.help("取消长截图 (Esc)")
                Button("保存", systemImage: "square.and.arrow.down") { session.handle(.save) }
                    .disabled(!session.ready).help("保存长截图 (空格)")
                Button("复制", systemImage: "doc.on.doc") { session.handle(.copy) }
                    .buttonStyle(.borderedProminent).disabled(!session.ready).help("复制长截图 (回车)")
            }.disabled(session.exporting)
        }.padding(14).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
