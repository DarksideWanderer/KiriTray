import AppKit
import ApplicationServices
import ScreenCaptureKit
import SwiftUI

struct ManagedWindow: Identifiable, Hashable {
    let id: CGWindowID
    let applicationPID: pid_t
    let applicationName: String
    let bundleIdentifier: String?
    let title: String
    let frame: CGRect
    let isOnScreen: Bool
}

/// Mouse-down invalidates a pending preview immediately. The menu can outlive
/// the button press, so we also check WindowServer just before presentation.
struct DockHoverPolicy {
    // Cover the system Dock label but keep native pop-up menus above us.
    static let previewLevel = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)
    private var resumeAfter: TimeInterval = 0

    mutating func press(_ type: NSEvent.EventType, modifiers: NSEvent.ModifierFlags,
                        insidePreview: Bool, now: TimeInterval) -> Bool {
        guard !insidePreview else { return false }
        let contextClick = type == .rightMouseDown || (type == .leftMouseDown && modifiers.contains(.control))
        resumeAfter = max(resumeAfter, now + (contextClick ? 0.6 : 0.2))
        return true
    }

    func allowsHover(now: TimeInterval, buttons: Int, modifiers: NSEvent.ModifierFlags) -> Bool {
        now >= resumeAfter && buttons == 0 && !modifiers.contains(.control)
    }

    static func hasMenu(_ windows: [[String: Any]]) -> Bool {
        let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
        return windows.contains {
            ($0[kCGWindowLayer as String] as? Int) == menuLevel &&
            ($0[kCGWindowAlpha as String] as? Double ?? 1) > 0
        }
    }
}

@MainActor
final class WindowManagerStore: ObservableObject {
    @Published private(set) var windows: [ManagedWindow] = []
    @Published var currentDesktopOnly = UserDefaults.standard.object(forKey: "TAIO.iDock.currentDesktopOnly") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(currentDesktopOnly, forKey: "TAIO.iDock.currentDesktopOnly")
            hidePanel()
            Task { await refreshAllWindows() }
        }
    }
    var onActivateWindow: ((CGWindowID, pid_t, Bool) -> Void)?
    private var catalogGeneration = 0
    private var browserVisible = false
    private var browserSnapshot: ([ManagedWindow], Int)?
    private var actionRevision = 0
    private var panelRequest = 0
    private var spaceObserver: NSObjectProtocol?
    private let catalogScanner = ITabScanner()
    private let catalogQueue = DispatchQueue(label: "TAIO.iDock.catalog", qos: .userInitiated)
    @Published private(set) var selectedApplicationName = ""
    @Published private(set) var totalWindowCount = 0
    @Published private(set) var isLoading = false
    @Published private(set) var selectedApplicationPID: pid_t?
    @Published var errorMessage: String?
    @Published var dockHoverEnabled = UserDefaults.standard.object(forKey: "TAIO.iDock.hoverEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(dockHoverEnabled, forKey: "TAIO.iDock.hoverEnabled")
            dockHoverEnabled ? startHoverMonitoring() : stopHoverMonitoring()
        }
    }
    @Published private(set) var isPanelVisible = false

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var hoverPolicy = DockHoverPolicy()
    private var lastHitTest: TimeInterval = 0
    private var trailingHit: Task<Void, Never>?
    private var hoverPID: pid_t?
    private var hoverSuspended = false
    private var hoverTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var panelController: WindowSwitcherPanelController?

    init() {
        if dockHoverEnabled { startHoverMonitoring() }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.hidePanel()
                if self.browserVisible { await self.refreshAllWindows() }
            }
        }
    }

    deinit {
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    }

    func setBrowserVisible(_ visible: Bool) {
        browserVisible = visible
    }

    func refreshAllWindows() async {
        catalogGeneration += 1
        let generation = catalogGeneration
        isLoading = true
        errorMessage = nil
        defer { if generation == catalogGeneration { isLoading = false } }
        guard AXIsProcessTrusted() else {
            windows = []; errorMessage = L10n.tr("window.lists.need.accessibility.previews.also.need.screen"); return
        }
        let own = NSApp.windows.filter { !($0 is NSPanel) && $0.level == .normal && $0.windowNumber > 0 }.map {
            ManagedWindow(id: CGWindowID($0.windowNumber), applicationPID: getpid(), applicationName: "TAIO",
                bundleIdentifier: Bundle.main.bundleIdentifier, title: $0.title, frame: $0.frame, isOnScreen: $0.isVisible)
        }
        let targetPID = isPanelVisible ? selectedApplicationPID : nil
        let scanned: [ManagedWindow] = await withCheckedContinuation { continuation in
            catalogQueue.async { [catalogScanner] in
                func attribute(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
                    var value: CFTypeRef?
                    guard AXUIElementCopyAttributeValue(e, key as CFString, &value) == .success else { return nil }
                    return value
                }
                let records = catalogScanner.scan(only: targetPID).compactMap { item -> ManagedWindow? in
                    guard let id = item.number else { return nil }
                    var point = CGPoint.zero, size = CGSize(width: 480, height: 300)
                    if let value = attribute(item.element, kAXPositionAttribute), CFGetTypeID(value) == AXValueGetTypeID() {
                        AXValueGetValue(unsafeBitCast(value, to: AXValue.self), .cgPoint, &point)
                    }
                    if let value = attribute(item.element, kAXSizeAttribute), CFGetTypeID(value) == AXValueGetTypeID() {
                        AXValueGetValue(unsafeBitCast(value, to: AXValue.self), .cgSize, &size)
                    }
                    return ManagedWindow(id: id, applicationPID: item.pid, applicationName: item.app,
                        bundleIdentifier: NSRunningApplication(processIdentifier: item.pid)?.bundleIdentifier,
                        title: item.title, frame: CGRect(origin: point, size: size), isOnScreen: false)
                }
                continuation.resume(returning: records)
            }
        }
        guard generation == catalogGeneration, !Task.isCancelled else { return }
        let visible = WindowDesktopScope.visibleIDs()
        totalWindowCount = (scanned + own).filter { !isPanelVisible || selectedApplicationPID == nil || $0.applicationPID == selectedApplicationPID }.count
        windows = (scanned + own).filter {
            WindowDesktopScope.allows($0.id, currentDesktopOnly: currentDesktopOnly, visibleIDs: visible) &&
            (!isPanelVisible || selectedApplicationPID == nil || $0.applicationPID == selectedApplicationPID)
        }.map {
            ManagedWindow(id: $0.id, applicationPID: $0.applicationPID, applicationName: $0.applicationName,
                bundleIdentifier: $0.bundleIdentifier, title: $0.title, frame: $0.frame, isOnScreen: visible.contains($0.id))
        }.sorted {
            if $0.applicationName != $1.applicationName { return $0.applicationName.localizedStandardCompare($1.applicationName) == .orderedAscending }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    func showAllWindows() { present(pid: nil, name: L10n.tr("all.windows"), anchor: nil) }
    private func present(pid: pid_t?, name: String, anchor: CGPoint?) {
        if anchor == nil { cancelHover() }
        if browserVisible && !isPanelVisible { browserSnapshot = (windows, totalWindowCount) }
        panelRequest += 1
        let request = panelRequest
        selectedApplicationPID = pid; selectedApplicationName = name
        isPanelVisible = true
        Task {
            await refreshAllWindows()
            guard request == panelRequest else { return }
            if let pid, anchor != nil, !canPresentHover(for: pid) {
                hidePanel()
                return
            }
            if panelController == nil { panelController = WindowSwitcherPanelController(store: self) }
            panelController?.show(anchor: anchor == nil ? nil : NSEvent.mouseLocation)
            // Images load lazily after the panel is visible; never wait for 24 captures.
        }
    }
    func hidePanel() {
        panelRequest += 1; catalogGeneration += 1
        cancelHover()
        panelController?.hide(); panelController = nil
        selectedApplicationPID = nil
        isPanelVisible = false; isLoading = false
        if let (allWindows, count) = browserSnapshot {
            windows = allWindows
            totalWindowCount = count
            browserSnapshot = nil
        }
    }
    func activate(_ window: ManagedWindow) {
        guard WindowDesktopScope.allows(window.id, currentDesktopOnly: currentDesktopOnly, visibleIDs: WindowDesktopScope.visibleIDs()) else {
            errorMessage = L10n.tr("window.left.this.desktop.refresh.the.list"); hidePanel(); return
        }
        hidePanel()
        guard let onActivateWindow else { errorMessage = L10n.tr("switcher.not.ready.retry.shortly"); return }
        onActivateWindow(window.id, window.applicationPID, currentDesktopOnly)
    }

    func minimize(_ window: ManagedWindow) { perform(.minimize, on: window) }
    func close(_ window: ManagedWindow) { perform(.close, on: window) }
    func toggleFullScreen(_ window: ManagedWindow) { perform(.fullScreen, on: window) }

    private func perform(_ action: AXWindowAction, on window: ManagedWindow) {
        let request = panelRequest
        actionRevision += 1
        let revision = actionRevision
        errorMessage = nil
        Task { [weak self, catalogQueue] in
            let sent = await withCheckedContinuation { continuation in
                catalogQueue.async {
                    continuation.resume(returning: AXWindowService.perform(
                        windowID: window.id, pid: window.applicationPID, action: action))
                }
            }
            if sent { try? await Task.sleep(for: .milliseconds(250)) }
            guard let self, self.actionRevision == revision else { return }
            if self.panelRequest == request && !sent {
                self.errorMessage = L10n.tr("action.failed.check.window.state.and.accessibility.access", "\(action.title)")
                return
            }
            guard self.browserVisible || (self.isPanelVisible && self.panelRequest == request) else { return }
            await self.refreshAllWindows()
        }
    }

    func quit(_ window: ManagedWindow) {
        NSRunningApplication(processIdentifier: window.applicationPID)?.terminate()
    }

    func thumbnail(for window: ManagedWindow) async -> NSImage? {
        await WindowPreviews.shared.image(windowID: window.id, pid: window.applicationPID)
    }

    func setHoverSuspended(_ active: Bool) {
        hoverSuspended = active
        if active {
            if isPanelVisible { hidePanel() } else { cancelHover() }
        }
    }

    private func startHoverMonitoring() {
        guard globalMonitor == nil, localMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handlePointer(event, local: false)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handlePointer(event, local: true)
            return event
        }
        if globalMonitor == nil && localMonitor == nil {
            errorMessage = L10n.tr("cannot.detect.dock.hover.grant.accessibility.and.input")
        }
    }

    private func stopHoverMonitoring() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        hidePanel()
    }

    private func cancelHover() {
        hoverPID = nil
        hoverTask?.cancel(); hoverTask = nil
        hideTask?.cancel(); hideTask = nil
        trailingHit?.cancel(); trailingHit = nil
    }

    private func handlePointer(_ event: NSEvent, local: Bool) {
        guard !hoverSuspended else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if event.type != .mouseMoved {
            // Keep the card alive until its click has completed.
            let inside = local && panelController?.owns(event.window) == true
            guard hoverPolicy.press(event.type, modifiers: event.modifierFlags, insidePreview: inside, now: now) else { return }
            if isPanelVisible { hidePanel() } else { cancelHover() }
            return
        }
        guard isPanelVisible || hoverTask != nil || DockApplicationResolver.nearDock(NSEvent.mouseLocation) else { return }
        if panelController?.containsMouse == true {
            hideTask?.cancel(); hideTask = nil
            trailingHit?.cancel(); trailingHit = nil
            return
        }
        // A final pointer position inside the throttle interval must not be
        // lost, otherwise a fast move can leave a preview hanging indefinitely.
        let remaining = 0.1 - (now - lastHitTest)
        if remaining > 0 {
            guard trailingHit == nil else { return }
            trailingHit = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                self?.trailingHit = nil
                self?.checkHover()
            }
        } else {
            trailingHit?.cancel(); trailingHit = nil
            checkHover()
        }
    }

    private var canHover: Bool {
        dockHoverEnabled && !hoverSuspended && hoverPolicy.allowsHover(
            now: ProcessInfo.processInfo.systemUptime, buttons: NSEvent.pressedMouseButtons, modifiers: NSEvent.modifierFlags)
    }

    private func canPresentHover(for pid: pid_t) -> Bool {
        guard canHover, hoverPID == pid,
              DockApplicationResolver.application(at: NSEvent.mouseLocation)?.processIdentifier == pid else { return false }
        let visible = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return !DockHoverPolicy.hasMenu(visible as? [[String: Any]] ?? [])
    }

    private func checkHover() {
        lastHitTest = ProcessInfo.processInfo.systemUptime
        guard canHover, panelController?.containsMouse != true else { return }
        guard let app = DockApplicationResolver.application(at: NSEvent.mouseLocation) else {
            hoverPID = nil
            hoverTask?.cancel(); hoverTask = nil
            if isPanelVisible, hideTask == nil {
                hideTask = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                    guard let self else { return }
                    self.hideTask = nil
                    if self.panelController?.containsMouse != true { self.hidePanel() }
                }
            }
            return
        }
        hideTask?.cancel(); hideTask = nil
        let pid = app.processIdentifier
        guard hoverPID != pid || (!isPanelVisible && hoverTask == nil) else { return }
        if isPanelVisible, selectedApplicationPID == pid, panelController != nil {
            hoverPID = pid
            return
        }
        if isPanelVisible { hidePanel() }
        hoverPID = pid
        hoverTask?.cancel()
        hoverTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.hoverTask = nil
            guard self.canPresentHover(for: pid) else { return }
            self.present(pid: pid, name: app.localizedName ?? L10n.tr("apps"), anchor: NSEvent.mouseLocation)
        }
    }

}

private enum DockApplicationResolver {
    static func nearDock(_ point: CGPoint) -> Bool {
        NSScreen.screens.contains { screen in
            screen.frame.contains(point) && (point.y - screen.frame.minY < 220 || point.x - screen.frame.minX < 220 || screen.frame.maxX - point.x < 220)
        }
    }

    // A global AX hit test may enter Chrome's web accessibility tree while
    // the pointer is over a video. Query only the Dock, never the app below it.
    private static func dockItem(at point: CGPoint) -> AXUIElement? {
        guard nearDock(point),
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
        let root = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.06)
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(root, Float(point.x), Float(top - point.y), &element) == .success,
              var item = element else { return nil }
        for _ in 0..<5 {
            var pid: pid_t = 0
            guard AXUIElementGetPid(item, &pid) == .success, pid == dock.processIdentifier else { return nil }
            AXUIElementSetMessagingTimeout(item, 0.06)
            if role(of: item) == "AXDockItem" {
                return subrole(of: item) == "AXApplicationDockItem" ? item : nil
            }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(item, kAXParentAttribute as CFString, &parent) == .success,
                  let parent, CFGetTypeID(parent) == AXUIElementGetTypeID() else { return nil }
            item = unsafeBitCast(parent, to: AXUIElement.self)
        }
        return nil
    }

    static func application(at point: CGPoint) -> NSRunningApplication? {
        guard let item = dockItem(at: point) else { return nil }
        let title = string(item, kAXTitleAttribute)
        let path = urlValue(item)?.standardizedFileURL.path
        return NSWorkspace.shared.runningApplications.first { app in
            if let path { return app.bundleURL?.standardizedFileURL.path == path }
            if let title, app.localizedName == title { return true }
            return false
        }
    }

    static func iconFrame(at point: CGPoint) -> CGRect? {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        guard let item = dockItem(at: point) else { return nil }
        var position: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(item, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(item, kAXSizeAttribute as CFString, &size) == .success,
              let position, let size, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero, z = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(position, to: AXValue.self), .cgPoint, &p),
              AXValueGetValue(unsafeBitCast(size, to: AXValue.self), .cgSize, &z) else { return nil }
        return CGRect(x: p.x, y: top - p.y - z.height, width: z.width, height: z.height)
    }

    private static func role(of element: AXUIElement) -> String? { string(element, kAXRoleAttribute) }
    private static func subrole(of element: AXUIElement) -> String? { string(element, kAXSubroleAttribute) }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func urlValue(_ element: AXUIElement) -> URL? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXURLAttribute as CFString, &value) == .success else { return nil }
        if let url = value as? URL { return url }
        if let string = value as? String { return URL(string: string) }
        return nil
    }
}

private enum AXWindowAction: String {
    case minimize, close, fullScreen

    var title: String {
        switch self {
        case .minimize: L10n.tr("minimize.window")
        case .close: L10n.tr("close.window")
        case .fullScreen: L10n.tr("toggle.full.screen.windowmanager")
        }
    }
}

private enum AXWindowService {
    static func perform(windowID: CGWindowID, pid: pid_t, action: AXWindowAction) -> Bool {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.25)
        for window in windows(of: application) {
            AXUIElementSetMessagingTimeout(window, 0.25)
            guard ITabWindowID.get(window) == windowID else { continue }
            switch action {
            case .minimize: return pressButton(of: window, attribute: kAXMinimizeButtonAttribute)
            case .close: return pressButton(of: window, attribute: kAXCloseButtonAttribute)
            case .fullScreen: return pressButton(of: window, attribute: kAXFullScreenButtonAttribute)
            }
        }
        return false
    }

    private static func windows(of application: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value) == .success,
              let array = value as? NSArray else { return [] }
        return array.compactMap { item in
            let value = item as CFTypeRef
            guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return unsafeBitCast(value, to: AXUIElement.self)
        }
    }

    private static func pressButton(of window: AXUIElement, attribute: String) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return false }
        let button = unsafeBitCast(value, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(button, 0.25)
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }
}

@MainActor
private final class WindowSwitcherPanelController: NSObject, NSWindowDelegate {
    weak var store: WindowManagerStore?
    private var panel: NSPanel?

    init(store: WindowManagerStore) {
        self.store = store
    }

    func show(anchor: CGPoint?) {
        guard let store else { return }
        let screen = anchor.flatMap { point in NSScreen.screens.first { $0.frame.contains(point) } } ?? NSScreen.main
        guard let screen else { return }
        let icon = anchor.flatMap { DockApplicationResolver.iconFrame(at: $0) }
        let layout = DockPreviewLayout(frames: store.windows.map(\.frame), availableWidth: screen.visibleFrame.width)
        let size = layout.panel
        if panel == nil {
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.level = DockHoverPolicy.previewLevel
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.delegate = self
            self.panel = panel
        }
        panel?.contentView = NSHostingView(rootView: WindowSwitcherView(store: store, layout: layout).frame(width: size.width, height: size.height))
        let edge = DockPreviewPlacement.Edge(rawValue: UserDefaults(suiteName: "com.apple.dock")?.string(forKey: "orientation") ?? "bottom") ?? .bottom
        let frame = DockPreviewPlacement.frame(size: size, icon: icon, screen: screen.frame, visible: screen.visibleFrame, edge: edge)
        panel?.setFrame(frame, display: true)
        panel?.orderFrontRegardless()
    }

    func owns(_ window: NSWindow?) -> Bool { window != nil && window === panel }
    var containsMouse: Bool { panel?.frame.contains(NSEvent.mouseLocation) == true }
    func hide() { panel?.orderOut(nil); panel?.contentView = nil; panel = nil }
    func windowWillClose(_ notification: Notification) { store?.hidePanel() }
}

struct WindowSwitcherView: View {
    @ObservedObject var store: WindowManagerStore
    let layout: DockPreviewLayout

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 5) {
                Text(store.selectedApplicationName).font(.system(size: 12, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                if layout.showTitles {
                    Text("\(store.windows.count)").monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 6).frame(height: 20)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(store.selectedApplicationName)
            .accessibilityValue(L10n.tr("of.windowmanager", "\(store.windows.count)", "\(store.totalWindowCount)"))
            .accessibilityIdentifier("iDock.windowCount")
            if let message = store.errorMessage {
                Text(message).font(.callout).multilineTextAlignment(.center).padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.windows.isEmpty {
                Text(L10n.tr("no.windows.in.scope")).font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 4) {
                        ForEach(store.windows) { window in
                            WindowPreviewTile(title: window.title, app: window.applicationName, pid: window.applicationPID,
                                              number: window.id, size: layout.thumbnail,
                                              showsTitle: layout.showTitles, showsIcon: store.selectedApplicationPID == nil) {
                                store.activate(window)
                            }
                            .accessibilityIdentifier("iDock.window.\(window.id)")
                        }
                    }
                }.scrollIndicators(.hidden)
            }
        }
        .padding(.horizontal, 4).padding(.top, 6).padding(.bottom, 4)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.12)))
        .onExitCommand { store.hidePanel() }
    }
}

struct WindowBrowserView: View {
    @EnvironmentObject private var store: WindowManagerStore
    @EnvironmentObject private var permissions: PermissionCenter

    private var grouped: [(String, [ManagedWindow])] {
        Dictionary(grouping: store.windows, by: \.applicationName)
            .map { ($0.key, $0.value) }
            .sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Toggle(L10n.tr("hover.over.dock.for.previews"), isOn: $store.dockHoverEnabled).toggleStyle(.switch)
                Spacer()
                Picker(L10n.tr("window.scope"), selection: $store.currentDesktopOnly) {
                    Text(L10n.tr("current.desktop.windowmanager")).tag(true)
                    Text(L10n.tr("all.desktops.windowmanager")).tag(false)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 200)
            }.padding(.horizontal, ToolStyle.inset).padding(.vertical, 12)
            Divider()
            PermissionInlineBanner(
                permission: .accessibility,
                title: L10n.tr("window.management.requires.accessibility"),
                detail: L10n.tr("read.and.switch.windows.minimize.close.or.toggle")
            )
            PermissionInlineBanner(permission: .screenRecording, title: L10n.tr("window.previews.need.screen.recording"),
                                   detail: L10n.tr("grant.access.to.show.window.thumbnails.above.the"))

            List {
                ForEach(grouped, id: \.0) { app, windows in
                    Section(app) {
                        ForEach(windows) { window in
                            HStack {
                                DockWindowThumbnail(window: window, store: store)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(window.title).lineLimit(1).truncationMode(.middle).help(window.title)
                                    Text(window.isOnScreen ? L10n.tr("current.desktop.windowmanager") : L10n.tr("other.desktops.hidden.or.minimized")).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(L10n.tr("switch")) { store.activate(window) }
                                Menu {
                                    Button(L10n.tr("minimize")) { store.minimize(window) }
                                    Button(L10n.tr("toggle.full.screen.windowmanager")) { store.toggleFullScreen(window) }
                                    Divider()
                                    Button(L10n.tr("close.window"), role: .destructive) { store.close(window) }
                                } label: { Label(L10n.tr("window.actions"), systemImage: "ellipsis.circle") }
                                    .menuStyle(.borderlessButton).labelStyle(.iconOnly).fixedSize().help(L10n.tr("window.actions"))
                            }
                        }
                    }
                }
            }
            .overlay {
                if store.isLoading { ProgressView(L10n.tr("reading.windows")) }
                else if grouped.isEmpty {
                    ToolEmptyState(title: L10n.tr("no.windows.found"), symbol: "macwindow", message: L10n.tr("open.a.window.or.choose.all.desktops")) {
                        Button(L10n.tr("reload")) { Task { await store.refreshAllWindows() } }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .scrollContentBackground(.hidden)
        .background(Color(nsColor: .windowBackgroundColor))
        .toolbar {
            Button(L10n.tr("refresh.windows"), systemImage: "arrow.clockwise") { Task { await store.refreshAllWindows() } }
            Menu {
                Button(L10n.tr("screen.recording.access")) { Task { _ = await permissions.request(.screenRecording); await store.refreshAllWindows() } }
                Button(L10n.tr("spaces.settings")) {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension")!)
                }
            } label: { Label(L10n.tr("preview.settings"), systemImage: "gearshape") }
        }
        .onAppear { store.setBrowserVisible(true) }
        .onDisappear { store.setBrowserVisible(false) }
        .task { await store.refreshAllWindows() }
        .alert(L10n.tr("window.management"), isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button(L10n.tr("ok")) { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
        .toolbar {
            Button(L10n.tr("show.all.windows")) { store.showAllWindows() }
            Button(L10n.tr("refresh")) { Task { await store.refreshAllWindows() } }
        }
    }
}

private struct DockWindowThumbnail: View {
    let window: ManagedWindow
    @ObservedObject var store: WindowManagerStore
    @State private var image: NSImage?
    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFit() }
            else { Image(systemName: "macwindow").font(.title).foregroundStyle(.secondary) }
        }
        .frame(width: 128, height: 80)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        .task(id: "\(window.applicationPID):\(window.id)") {
            image = nil
            let refreshed = await store.thumbnail(for: window)
            if !Task.isCancelled { image = refreshed }
        }
    }
}
