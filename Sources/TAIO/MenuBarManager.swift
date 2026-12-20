import AppKit
import ApplicationServices
import Darwin
import Combine
import OSLog
import ServiceManagement

struct ManagedMenuBarItem: Identifiable, Hashable {
    let id: String
    let title: String
    let applicationName: String
    let help: String?
    let originalPosition: CGPoint?
    let size: CGSize?
    let positionSettable: Bool
    let ownerPID: pid_t
    let windowID: CGWindowID?
    let element: AXUIElement?

    static func == (lhs: ManagedMenuBarItem, rhs: ManagedMenuBarItem) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    var canHide: Bool {
        if id.hasPrefix("com.apple.controlcenter|") { return false }
        let systemName = applicationName.lowercased()
        if ["control center", "控制中心", "コントロールセンター", "제어 센터"].contains(where: systemName.contains) { return false }
        let systemTitle = title.lowercased()
        return !["clock", "时钟", "時鐘", "時計", "시계"].contains(where: systemTitle.contains) && !systemTitle.contains("siri")
    }
}

enum MenuBarDisplayBarPosition: String, CaseIterable, Identifiable, Codable {
    case top, bottom
    var id: String { rawValue }
    var title: String { self == .top ? L10n.tr("top") : L10n.tr("bottom") }
}

enum MenuBarMode: String, CaseIterable, Identifiable, Codable {
    case normal
    case aggregate
    var id: String { rawValue }
    var title: String { self == .normal ? L10n.tr("standard") : L10n.tr("grouped") }
    var detail: String {
        self == .normal
            ? L10n.tr("show.or.hide.movable.icons.in.the.menu")
            : L10n.tr("click.the.menu.bar.button.to.access.hidden")
    }
}

struct ResolvedMenuBarWindow: Hashable {
    let windowID: CGWindowID
    let frame: CGRect
}

private struct MenuBarDragOperation: Sendable {
    let start: CGPoint
    let end: CGPoint
    let pid: pid_t
    let windowID: CGWindowID?
}

@MainActor
final class MenuBarManagerStore: NSObject, ObservableObject {
    @Published private(set) var items: [ManagedMenuBarItem] = []
    @Published private(set) var visibilityModes: [String: MenuBarVisibilityMode] = [:]
    @Published private(set) var orderedItemIDs: [String] = [] {
        didSet { liveOrder.removeAll(keepingCapacity: true) }
    }
    private var liveOrder: [String] = []
    @Published private(set) var layoutDragActive = false
    private var layoutDragEndTimer: Timer?
    @Published private(set) var itemImages: [String: NSImage] = [:]
    @Published var errorMessage: String? { didSet { if errorMessage == nil { loginIssue = false } } }
    @Published var notchWarning = ""
    @Published private(set) var isAggregationPanelVisible = false
    @Published var displayBarVisible = UserDefaults.standard.object(forKey: "TAIO.iBar.displayBarVisible") as? Bool ?? false {
        didSet {
            UserDefaults.standard.set(displayBarVisible, forKey: "TAIO.iBar.displayBarVisible")
            displayBarVisible ? showDisplayBar() : hideDisplayBar()
        }
    }
    @Published var mode: MenuBarMode = MenuBarMode(
        rawValue: UserDefaults.standard.string(forKey: "TAIO.iBar.mode") ?? ""
    ) ?? .normal {
        didSet {
            UserDefaults.standard.set(mode.rawValue, forKey: "TAIO.iBar.mode")
            switch mode {
            case .normal:
                displayBarVisible = false
            case .aggregate:
                displayBarVisible = true
            }
        }
    }
    @Published var displayBarPosition: MenuBarDisplayBarPosition = MenuBarDisplayBarPosition(
        rawValue: UserDefaults.standard.string(forKey: "TAIO.iBar.displayBarPosition") ?? ""
    ) ?? .top {
        didSet {
            UserDefaults.standard.set(displayBarPosition.rawValue, forKey: "TAIO.iBar.displayBarPosition")
            if isAggregationPanelVisible { displayBarController?.reposition(position: displayBarPosition) }
        }
    }
    @Published var gapWidth: Double = UserDefaults.standard.double(forKey: "TAIO.iBar.gapWidth") {
        didSet {
            UserDefaults.standard.set(gapWidth, forKey: "TAIO.iBar.gapWidth")
            updateSpacer()
        }
    }
    lazy var shortcuts = MenuBarShortcuts { [weak self] id in
        guard let self else { return }
        self.refresh(captureImages: false)
        guard let item = self.items.first(where: { $0.id == id }) else { return }
        self.activate(item)
    }

    private var displayBarController: MenuBarDisplayBarController?
    private var spacerItem: NSStatusItem?
    private let scheduler = MenuBarRefreshScheduler()
    private var inspectorVisible = false
    private var savedModes: [String: MenuBarVisibilityMode] = [:]
    private var savedOrder: [String] = []
    private var accessibilityTask: Task<Void, Never>?
    private var accessibilityItems: [MenuBarAccessibilityReader.Item] = []
    private var lastAccessibilityRead = Date.distantPast
    private var menuEdgeTask: Task<Void, Never>?
    private var cachedMenuEdge: (pid: pid_t, edge: CGFloat?, date: Date)?
    private var isMovingItems = false
    private var isApplyingLayout = false
    private var activationTask: Task<Void, Never>?
    private let visibilityKey = "TAIO.iBar.visibilityModes"
    private let orderKey = "TAIO.iBar.orderedItemIDs"

    @Published var autoHideDelay: Double = UserDefaults.standard.object(forKey: "TAIO.iBar.autoHideDelay") as? Double ?? 3 {
        didSet {
            UserDefaults.standard.set(autoHideDelay, forKey: "TAIO.iBar.autoHideDelay")
            displayBarController?.panel?.scheduleDismiss(after: autoHideDelay)
        }
    }
    @Published var trigger = UserDefaults.standard.string(forKey: "TAIO.iBar.trigger") ?? "button" {
        didSet {
            UserDefaults.standard.set(trigger, forKey: "TAIO.iBar.trigger")
            hoverTask?.cancel()
            hoverTask = nil
            updateInputMonitoring()
        }
    }
    @Published var controlSymbol = UserDefaults.standard.string(forKey: "TAIO.iBar.controlSymbol") ?? "menubar.rectangle" {
        didSet {
            UserDefaults.standard.set(controlSymbol, forKey: "TAIO.iBar.controlSymbol")
            controlItem?.button?.image = NSImage(systemSymbolName: controlSymbol, accessibilityDescription: L10n.tr("show.hidden.icons"))
        }
    }
    @Published var monitorEnabled = UserDefaults.standard.object(forKey: "TAIO.iBar.monitorEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(monitorEnabled, forKey: "TAIO.iBar.monitorEnabled")
            waitingForInput = false
            pendingDelay = nil
            if !monitorEnabled {
                layoutTask?.cancel()
                urgentReconcile = false
                requestedLayoutTask?.cancel()
                supervisionStatus = L10n.tr("auto.arrange.paused")
            } else {
                consecutiveFailures = 0
                nextAttempt = Date().addingTimeInterval(2)
                needsReconcile = true
            }
            drift.reset()
            scheduleRefresh()
        }
    }
    private let layoutLog = Logger(subsystem: "com.darkside.TAIO", category: "ibar-layout")
    @Published private(set) var supervisionStatus = L10n.tr("waiting.for.menu.bar") {
        didSet {
            guard oldValue != supervisionStatus else { return }
            controlItem?.button?.toolTip = L10n.tr("taio.menu.bar") + supervisionStatus
            // Status messages contain only localized state and retry intervals.
            layoutLog.info("Layout: \(self.supervisionStatus, privacy: .public)")
        }
    }
    @Published private(set) var loginEnabled = SMAppService.mainApp.status == .enabled
    private var boundaryItem: NSStatusItem?
    private var controlItem: NSStatusItem?
    private var controlTarget: MenuBarControlTarget?
    private var inputMonitor: Any?
    private var inputMask: NSEvent.EventTypeMask = []
    private var localInputMonitor: Any?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var sleeping = false
    private var inactiveSession = false
    private var sessionSuspended: Bool { sleeping || inactiveSession }
    private var layoutRevision = 0
    private var consecutiveFailures = 0
    private var urgentReconcile = false
    private var editedItemID: String?
    private var requestedLayoutTask: Task<Void, Never>?
    private var hoverTask: Task<Void, Never>?
    private var layoutTask: Task<Void, Never>?
    private var drift = MenuBarDrift()
    private var currentBoundary: ResolvedMenuBarWindow?
    private var retriedMissingBoundary = false
    private var dividerFailures = 0
    private var nextDividerAttempt = Date.distantPast
    private var placementFailures = 0
    private var nextPlacementAttempt = Date.distantPast
    private var retiredDividerID: CGWindowID?
    private var fixedFrames: [CGRect] = []
    private let iconCapture = MenuBarIconCapture()
    private var restoringItem = false
    private var needsReconcile = true
    private var deferredForBrowser = false
    private var nextAttempt = Date.distantPast
    private var waitingForInput = false
    private var pendingDelay: TimeInterval?
    private var isTerminating = false
    private var observers: [NSObjectProtocol] = []
    private var temporaryItemID: String?
    private var returnTask: Task<Void, Never>?
    private var ownerFilter = MenuBarOwnerFilter()
    private var sessionIdentities: [CGWindowID: (pid: pid_t, base: String, id: String, named: Bool)] = [:]

    override init() {
        super.init()
        if let data = UserDefaults.standard.data(forKey: visibilityKey),
           let saved = try? JSONDecoder().decode([String: MenuBarVisibilityMode].self, from: data) { visibilityModes = saved }
        orderedItemIDs = UserDefaults.standard.stringArray(forKey: orderKey) ?? []
        savedModes = visibilityModes
        savedOrder = orderedItemIDs
        let target = MenuBarControlTarget(store: self)
        controlTarget = target
        let control = NSStatusBar.system.statusItem(withLength: 26)
        control.autosaveName = "TAIO.iBar.control"
        control.button?.image = NSImage(systemSymbolName: controlSymbol, accessibilityDescription: L10n.tr("show.hidden.icons"))
        control.button?.target = target
        control.button?.action = #selector(MenuBarControlTarget.click(_:))
        control.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        control.button?.toolTip = L10n.tr("taio.menu.bar.menubarmanager")
        controlItem = control
        installDivider()
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.shutdown() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.environmentChanged() }
        })
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if name == NSWorkspace.willSleepNotification { self.sleeping = true } else { self.inactiveSession = true }
                    self.pauseLayoutForInteraction()
                    self.hideAggregationPanel()
                }
            })
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if name == NSWorkspace.didWakeNotification { self?.sleeping = false } else { self?.inactiveSession = false }
                    self?.environmentChanged()
                }
            })
        }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.activeSpaceDidChangeNotification] {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.workspaceChanged() }
            })
        }
        workspaceObservers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.frontmostChanged() }
        })
        _ = shortcuts
        scheduleRefresh()
        if monitorEnabled {
            Task { @MainActor [weak self] in
                guard let self, self.monitorEnabled, !self.isTerminating else { return }
                self.supervise()
            }
        }
    }

    private(set) var loginIssue = false

    func setLoginEnabled(_ enabled: Bool) {
        loginIssue = false
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginEnabled = SMAppService.mainApp.status == .enabled
            if enabled && !loginEnabled {
                loginIssue = true
                errorMessage = L10n.tr("allow.taio.in.login.items.in.system.settings")
            }
        } catch { loginIssue = true; errorMessage = error.localizedDescription }
    }

    private func shutdown() {
        isTerminating = true
        endLayoutDrag()
        requestedLayoutTask?.cancel()
        displayBarController?.hide()
        layoutTask?.cancel(); returnTask?.cancel(); hoverTask?.cancel()
        accessibilityTask?.cancel(); menuEdgeTask?.cancel(); activationTask?.cancel()
        iconCapture.cancel()
        scheduler.cancel()
        boundaryItem?.length = 20
        removeInputMonitors()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
    }

    // When synchronized in button mode, ignore pointer motion. One mouse-up
    // hint can bring a check forward without increasing the steady timer rate.
    private func updateInputMonitoring() {
        let active = isApplyingLayout || isMovingItems || activationTask != nil
        let pending = !deferredForBrowser && (urgentReconcile || restoringItem ||
            (monitorEnabled && needsReconcile && nextAttempt.timeIntervalSinceNow <= 3))
        let available = !sessionSuspended && !longCaptureInteraction
        let tracking = active || (available && !isAggregationPanelVisible && (trigger != "button" || pending))
        let watchRelease = available && monitorEnabled && !needsReconcile &&
            !layoutDragActive && !isAggregationPanelVisible && temporaryItemID == nil
        guard !isTerminating, tracking || watchRelease || isAggregationPanelVisible else {
            removeInputMonitors()
            return
        }
        // While the panel is open, layout and menu-bar triggers are paused.
        // A click outside must dismiss it without also re-triggering it.
        let inputEvents: NSEvent.EventTypeMask = tracking ? MenuBarInteraction.mouseEvents :
            (isAggregationPanelVisible ? MenuBarDisplayPanel.clicks : .leftMouseUp)
        guard inputMask != inputEvents || inputMonitor == nil else { return }
        removeInputMonitors()
        inputMask = inputEvents
        if tracking { MenuBarInteraction.shared.beginObservation() }
        inputMonitor = NSEvent.addGlobalMonitorForEvents(matching: inputEvents) { [weak self] event in
            if tracking { MenuBarInteraction.shared.observe(event) }
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.isAggregationPanelVisible, MenuBarDisplayPanel.clicks.contains(.init(type: event.type)) {
                    self.hideAggregationPanel()
                    return
                }
                if event.type == .leftMouseUp {
                    self.checkForExternalMove(event)
                    return
                }
                guard (self.trigger == "hover" && event.type == .mouseMoved) ||
                    (self.trigger == "click" && event.type == .leftMouseDown) else { return }
                self.handleTrigger(event)
            }
        }
        guard tracking || isAggregationPanelVisible else { return }
        localInputMonitor = NSEvent.addLocalMonitorForEvents(matching: inputEvents) { [weak self] event in
            if tracking { MenuBarInteraction.shared.observe(event) }
            MainActor.assumeIsolated {
                guard let self, self.isAggregationPanelVisible,
                      let panel = self.displayBarController?.panel,
                      panel.shouldDismiss(for: event, toggle: self.controlItem?.button?.window) else { return }
                self.hideAggregationPanel()
            }
            return event
        }
    }

    private func checkForExternalMove(_ event: NSEvent) {
        guard monitorEnabled, !needsReconcile, !isApplyingLayout, !isMovingItems,
              !isAggregationPanelVisible, temporaryItemID == nil,
              MenuBarInteraction.suggestsLayoutChange(event, divider: currentBoundary?.frame) else { return }
        // Switch observers after the current event is delivered. A manual
        // drag never replaces the user's saved order or visibility modes.
        Task { @MainActor [weak self] in
            guard let self, self.monitorEnabled, !self.needsReconcile, !self.isTerminating,
                  !self.sessionSuspended, !self.longCaptureInteraction else { return }
            self.workspaceChanged()
        }
    }

    private func removeInputMonitors() {
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
        if let localInputMonitor { NSEvent.removeMonitor(localInputMonitor) }
        inputMonitor = nil
        localInputMonitor = nil
        inputMask = []
    }

    private func handleTrigger(_ event: NSEvent) {
        guard trigger != "button", !isMovingItems, !longCaptureInteraction, !sessionSuspended else { return }
        let point = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }),
              point.y >= screen.frame.maxY - systemMenuBarHeight(for: screen) else { hoverTask?.cancel(); hoverTask = nil; return }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let quartz = CGPoint(x: point.x, y: primaryHeight - point.y)
        // Only trigger in the blank space, never over an application menu or status icon.
        guard let menuRight = applicationMenuRightEdge(), quartz.x > menuRight,
              !items.contains(where: { $0.frame?.contains(quartz) == true }),
              controlItem?.button?.window?.frame.contains(point) != true else { hoverTask?.cancel(); hoverTask = nil; return }
        if trigger == "click", event.type == .leftMouseDown { showAggregationPanel() }
        if trigger == "hover", hoverTask == nil, !isAggregationPanelVisible {
            hoverTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                self?.showAggregationPanel()
            }
        }
    }

    private var longCaptureInteraction = false
    func setLongCaptureInteraction(_ active: Bool) {
        longCaptureInteraction = active
        if active {
            pauseLayoutForInteraction()
            hideAggregationPanel()
        } else {
            nextAttempt = Date().addingTimeInterval(3)
        }
        scheduleRefresh()
    }

    private var refreshPolicy: MenuBarRefreshPolicy {
        MenuBarRefreshPolicy(
            monitoring: monitorEnabled, inspector: inspectorVisible, panel: isAggregationPanelVisible,
            suspended: sessionSuspended || longCaptureInteraction || isTerminating || layoutDragActive ||
                isMovingItems || isApplyingLayout || activationTask != nil || temporaryItemID != nil,
            requested: urgentReconcile || restoringItem, needsCheck: needsReconcile, deferredForBrowser: deferredForBrowser,
            retryAfter: nextAttempt.timeIntervalSinceNow, pendingDelay: pendingDelay
        )
    }

    private func environmentChanged() {
        pauseLayoutForInteraction()
        consecutiveFailures = 0
        nextDividerAttempt = .distantPast
        nextPlacementAttempt = .distantPast
        placementFailures = 0
        if deferredForBrowser { pendingDelay = 3 }
        nextAttempt = Date().addingTimeInterval(3)
        scheduleRefresh()
    }

    private func workspaceChanged() {
        guard monitorEnabled || inspectorVisible || isAggregationPanelVisible else { return }
        drift.reset()
        waitingForInput = false
        pendingDelay = deferredForBrowser ? 1 : nil
        needsReconcile = true
        // Coalesce launch bursts without postponing a pending check or shortening failure backoff.
        scheduleRefresh(earlierOnly: true)
    }

    private func scheduleRefresh(earlierOnly: Bool = false) {
        updateInputMonitoring()
        let policy = refreshPolicy
        if policy.icons == .none {
            iconCapture.cancel()
            if (!inspectorVisible && !isAggregationPanelVisible || longCaptureInteraction || sessionSuspended) && !itemImages.isEmpty { itemImages = [:] }
        }
        scheduler.schedule(policy, earlierOnly: earlierOnly) { [weak self] in self?.supervise() }
    }

    private func supervise() {
        defer { scheduleRefresh() }
        let policy = refreshPolicy
        guard policy.interval != nil else { return }
        pendingDelay = nil
        // While a known correction is waiting on physical input, check only
        // the idle clock. Re-read geometry once when an attempt is possible.
        if waitingForInput && policy.icons == .none && !urgentReconcile {
            let remaining = MenuBarInteraction.shared.remainingIdleDelay
            if remaining > 0 || NSEvent.pressedMouseButtons != 0 {
                pendingDelay = remaining > 0 ? max(0.15, remaining) : 0.5
                return
            }
        }
        waitingForInput = false
        refresh(captureImages: policy.icons != .none)
        guard !isAggregationPanelVisible, monitorEnabled || urgentReconcile || restoringItem else { return }
        guard let boundary = currentBoundary?.frame, !items.isEmpty else {
            drift.reset()
            // A just-created NSStatusItem may not have a WindowServer entry yet.
            needsReconcile = !retriedMissingBoundary
            if needsReconcile && deferredForBrowser { pendingDelay = 1 }
            retriedMissingBoundary = true
            urgentReconcile = false
            restoringItem = false
            supervisionStatus = L10n.tr("waiting.for.menu.bar.layout")
            return
        }
        retriedMissingBoundary = false
        // Restore the hidden section even when the browser guard forbids drags.
        // Always verify the actual placement before making the divider wide.
        let entries = layoutEntries
        if repositionDividerIfNeeded(entries, boundary: boundary) { return }
        if updateDivider(entries) { return }
        if MenuBarLayoutPolicy.isSynchronized(entries, boundary: boundary) {
            deferredForBrowser = false
            drift.reset()
            needsReconcile = false
            urgentReconcile = false
            restoringItem = false
            editedItemID = nil
            consecutiveFailures = 0
            if supervisionStatus != L10n.tr("layout.synced") { supervisionStatus = L10n.tr("layout.synced") }
            return
        }
        guard Date() >= nextAttempt, !deferForBrowser() else { return }
        needsReconcile = true
        let signature = items.sorted { ($0.frame?.midX ?? 0) < ($1.frame?.midX ?? 0) }.map {
            "\($0.ownerPID)/\($0.windowID ?? 0)/\(($0.frame?.midX ?? 0) < boundary.midX)"
        }
        if drift.confirm(signature) || urgentReconcile || restoringItem {
            applyLayout()
        } else {
            pendingDelay = 0.25
        }
    }

    private static let dividerName = "TAIO.iBar.boundary"

    private func installDivider(position: CGFloat? = nil) {
        if let existing = boundaryItem {
            retiredDividerID = currentBoundary?.windowID
            NSStatusBar.system.removeStatusItem(existing)
            boundaryItem = nil
            currentBoundary = nil
        }
        if let position {
            UserDefaults.standard.set(Double(position), forKey: "NSStatusItem Preferred Position " + Self.dividerName)
        }
        let divider = NSStatusBar.system.statusItem(withLength: 20)
        divider.autosaveName = Self.dividerName
        divider.button?.title = ""
        divider.button?.toolTip = L10n.tr("hidden.section.divider")
        boundaryItem = divider
    }

    private func repositionDividerIfNeeded(_ entries: [MenuBarLayoutPolicy.Entry], boundary: CGRect) -> Bool {
        guard let width = NSScreen.screens.first?.frame.width,
              let position = MenuBarLayoutPolicy.dividerPosition(entries, boundary: boundary,
                                                               fixed: fixedFrames, screenWidth: width) else {
            placementFailures = 0
            nextPlacementAttempt = .distantPast
            return false
        }
        guard Date() >= nextPlacementAttempt else { return false }
        guard NSEvent.pressedMouseButtons == 0,
              let pointer = CGEvent(source: nil)?.location, !boundary.insetBy(dx: -width, dy: -2).contains(pointer),
              !hasBlockingMenu() else {
            // Don't resize a partial section under the pointer or put a
            // passive repair on the browser's much longer drag-backoff timer.
            deferredForBrowser = Self.browserProtected
            needsReconcile = true
            pendingDelay = 2
            nextAttempt = .distantPast
            return true
        }
        placementFailures += 1
        nextPlacementAttempt = Date().addingTimeInterval(MenuBarRetryPolicy.delay(failures: placementFailures))
        installDivider(position: position)
        drift.reset()
        deferredForBrowser = Self.browserProtected
        needsReconcile = true
        nextAttempt = .distantPast
        nextDividerAttempt = .distantPast
        pendingDelay = 0.18
        supervisionStatus = L10n.tr("collapsing.hidden.section")
        layoutLog.info("Repositioning own divider without mouse input. Offset=\(position)")
        return true
    }

    private func boundaryWindow(in windows: [[String: Any]]) -> ResolvedMenuBarWindow? {
        let activeID = boundaryItem?.button?.window?.windowNumber
        var named: ResolvedMenuBarWindow?
        for window in windows {
            guard (window[kCGWindowOwnerPID as String] as? Int32) == ProcessInfo.processInfo.processIdentifier,
                  let id = window[kCGWindowNumber as String] as? UInt32,
                  id != retiredDividerID || activeID == Int(id),
                  let raw = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: raw) else { continue }
            let resolved = ResolvedMenuBarWindow(windowID: id, frame: frame)
            if activeID == Int(id) { return resolved }
            // An old named window can linger for one refresh after replacement.
            if window[kCGWindowName as String] as? String == Self.dividerName,
               named == nil || window[kCGWindowIsOnscreen as String] as? Bool == true {
                named = resolved
            }
        }
        return named
    }

    private var layoutEntries: [MenuBarLayoutPolicy.Entry] {
        orderedItems.filter { $0.canHide }.compactMap { item -> MenuBarLayoutPolicy.Entry? in
            guard let frame = item.frame else { return nil }
            return .init(id: item.id, frame: frame, mode: visibilityMode(for: item))
        }
    }

    private func layoutHasDrifted() -> Bool {
        guard let boundary = currentBoundary?.frame else { return true }
        return !MenuBarLayoutPolicy.isSynchronized(layoutEntries, boundary: boundary)
    }

    /// Always decide from a single WindowServer snapshot. A deferred sort, a
    /// failed move or an item being temporarily shown must not expand the group.
    @discardableResult
    private func updateDivider(_ entries: [MenuBarLayoutPolicy.Entry]? = nil) -> Bool {
        guard let boundary = currentBoundary?.frame, let divider = boundaryItem,
              !isTerminating, !sessionSuspended, !longCaptureInteraction,
              !layoutDragActive, temporaryItemID == nil else { return false }
        let change = MenuBarLayoutPolicy.dividerChange(entries ?? layoutEntries, boundary: boundary, fixed: fixedFrames)
        guard change != .keep else {
            dividerFailures = 0
            nextDividerAttempt = .distantPast
            return false
        }
        if Date() < nextDividerAttempt {
            needsReconcile = true
            nextAttempt = nextDividerAttempt
            return true
        }
        // Keep the right edge in place. A wide status item pushes only the
        // icons on its left past the display. Never draw or intercept over them.
        let width = max(5_000, (NSScreen.screens.first?.frame.width ?? 0) + 512)
        let target: CGFloat = change == .collapse ? width : 20
        divider.button?.title = ""
        if abs(divider.length - target) <= 1 {
            // The requested length alone is not evidence that macOS applied it.
            dividerFailures += 1
            nextDividerAttempt = Date().addingTimeInterval(MenuBarRetryPolicy.delay(failures: dividerFailures))
            nextAttempt = nextDividerAttempt
            supervisionStatus = L10n.tr("divider.pending.retrying.later")
            divider.length = divider.length == target ? target + 1 : target
        } else {
            divider.length = target
            deferredForBrowser = Self.browserProtected
            pendingDelay = 0.12
            supervisionStatus = change == .collapse ? L10n.tr("collapsing.hidden.section") : L10n.tr("restoring.visible.section")
            nextAttempt = .distantPast
        }
        drift.reset()
        needsReconcile = true
        return true
    }

    private func requestLayoutUpdate() {
        urgentReconcile = true
        nextDividerAttempt = .distantPast
        waitingForInput = false
        pendingDelay = nil
        drift.reset()
        needsReconcile = true
        nextAttempt = .distantPast
        updateInputMonitoring()
        requestedLayoutTask?.cancel()
        requestedLayoutTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
            guard let self, self.urgentReconcile else { return }
            self.applyLayout()
            self.scheduleRefresh()
        }
    }

    func startInspectorRefresh() {
        inspectorVisible = true
        refresh(captureImages: true)
        scheduleRefresh()
    }

    func stopInspectorRefresh() {
        inspectorVisible = false
        if isAggregationPanelVisible { updateImages() }
        scheduleRefresh()
    }

    func refresh(captureImages: Bool = true) {
        guard !layoutDragActive, !sessionSuspended, !longCaptureInteraction, !isTerminating else { return }
        currentBoundary = nil
        fixedFrames.removeAll(keepingCapacity: true)
        ownerFilter.beginRefresh()
        var sawWindowCandidate = false
        var found: [ManagedMenuBarItem] = []
        let statusLayer = Int(CGWindowLevelForKey(.statusWindow))
        let menuLayer = Int(CGWindowLevelForKey(.mainMenuWindow))
        var unnamed = Set<CGWindowID>()
        var namedOwners = Set<pid_t>()
        if let windows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            let reference = boundaryWindow(in: windows)
            let primaryWidth = NSScreen.screens.first?.frame.width ?? .infinity
            if let reference, MenuBarRetryPolicy.isActiveBar(reference.frame) { currentBoundary = reference }
            for entry in windows {
                guard let layer = entry[kCGWindowLayer as String] as? NSNumber,
                      layer.intValue == statusLayer || layer.intValue == menuLayer,
                      let owner = entry[kCGWindowOwnerPID as String] as? NSNumber,
                      let windowNumber = entry[kCGWindowNumber as String] as? NSNumber,
                      let rawBounds = entry[kCGWindowBounds as String] as? NSDictionary,
                      let bounds = CGRect(dictionaryRepresentation: rawBounds),
                      bounds.height >= 18,
                      bounds.height <= 64,
                      bounds.width >= 8,
                      bounds.width <= 600 else { continue }
                let windowName = entry[kCGWindowName as String] as? String
                let hasName = windowName?.isEmpty == false
                let onScreen = (entry[kCGWindowIsOnscreen as String] as? Bool) == true
                guard windowName != "System Status Item Clone",
                      MenuBarRetryPolicy.belongsToBar(bounds, divider: reference?.frame, primaryWidth: primaryWidth, hasName: hasName),
                      MenuBarRetryPolicy.isLayoutCandidate(bounds, onScreen: onScreen, hasName: hasName) else { continue }
                if owner.int32Value == ProcessInfo.processInfo.processIdentifier {
                    if onScreen, windowNumber.uint32Value != reference?.windowID, windowName != Self.dividerName {
                        fixedFrames.append(bounds)
                    }
                    continue
                }
                let rawName = entry[kCGWindowOwnerName as String] as? String
                let ownerName = rawName ?? L10n.tr("unknown.app")
                guard ownerName != "Window Server" else { continue }
                sawWindowCandidate = true
                guard ownerFilter.includes(owner.int32Value, hasLiveWindow: true) else { continue }
                let title = hasName ? windowName! : ownerName
                let known = sessionIdentities[windowNumber.uint32Value]
                let identifier: String
                if let known, known.pid == owner.int32Value, known.named || !hasName {
                    identifier = known.base
                } else {
                    // A fallback first seen during a Space change must not
                    // override a real identifier for the rest of the session.
                    sessionIdentities[windowNumber.uint32Value] = nil
                    identifier = stableMenuBarIdentifier(ownerPID: owner.int32Value, ownerName: rawName ?? "未知应用",
                                                         title: hasName ? title : rawName ?? "未知应用")
                }
                if hasName || sessionIdentities[windowNumber.uint32Value]?.named == true {
                    namedOwners.insert(owner.int32Value)
                } else {
                    unnamed.insert(windowNumber.uint32Value)
                }
                let item = ManagedMenuBarItem(
                    id: identifier,
                    title: title,
                    applicationName: ownerName,
                    help: nil,
                    originalPosition: bounds.origin,
                    size: bounds.size,
                    positionSettable: true,
                    ownerPID: pid_t(owner.int32Value),
                    windowID: CGWindowID(windowNumber.uint32Value),
                    element: nil
                )
                // WindowServer keeps inactive Control Center extras at their
                // former positive x coordinate, overlapping the live row.
                if !item.canHide && onScreen { fixedFrames.append(bounds) }
                found.append(item)
            }
            // Same-size displays can overlap in Quartz coordinates. Prefer
            // the named originals over anonymous mirrors of the same owner.
            if !unnamed.isEmpty {
                found.removeAll { item in
                    guard let id = item.windowID, unnamed.contains(id), namedOwners.contains(item.ownerPID) else { return false }
                    return item.frame?.maxX ?? 0 <= 0
                }
            }
        }
        if !sawWindowCandidate, inspectorVisible || isAggregationPanelVisible {
            found = discoverViaAccessibility()
        }
        if !sawWindowCandidate && found.isEmpty {
            // Keep known-good rows through a transient WindowServer failure,
            // but never keep a removed application alive via the last snapshot.
            currentBoundary = nil
            let remaining = items.filter { ownerFilter.includes($0.ownerPID, hasLiveWindow: false) }
            if remaining.count != items.count {
                liveOrder = remaining.map(\.id)
                publish(remaining, captureImages: captureImages)
            }
            return
        }
        let live = Dictionary(found.compactMap { item in item.windowID.map { ($0, item.ownerPID) } }, uniquingKeysWith: { first, _ in first })
        sessionIdentities = sessionIdentities.filter { live[$0.key] == $0.value.pid }
        let duplicates = Dictionary(grouping: found, by: \.id)
        found = found.sorted { ($0.originalPosition?.x ?? 0) < ($1.originalPosition?.x ?? 0) }.map { item in
            guard let windowID = item.windowID else { return item }
            let identity: String
            if let existing = sessionIdentities[windowID] { identity = existing.id }
            else if (duplicates[item.id]?.count ?? 0) > 1 {
                let used = Set(sessionIdentities.values.map(\.id))
                var slot = 1
                while used.contains("\(item.id)|slot:\(slot)") { slot += 1 }
                identity = "\(item.id)|slot:\(slot)"
            } else { identity = item.id }
            sessionIdentities[windowID] = (item.ownerPID, item.id, identity, !unnamed.contains(windowID))
            return ManagedMenuBarItem(id: identity, title: item.title, applicationName: item.applicationName, help: item.help, originalPosition: item.originalPosition, size: item.size, positionSettable: item.positionSettable, ownerPID: item.ownerPID, windowID: item.windowID, element: item.element)
        }
        var foundMap: [String: ManagedMenuBarItem] = [:]
        for item in found { foundMap[item.id] = item }
        // Geometry changes on every drag. Resolve historical IDs only when
        // the set of live icons or the requested order changes.
        if liveOrder.count != foundMap.count || !liveOrder.allSatisfy({ foundMap[$0] != nil }) {
            let merged = MenuBarLayoutPolicy.merge(saved: orderedItemIDs, discovered: found.map(\.id))
            if orderedItemIDs != merged { orderedItemIDs = merged }
            liveOrder = merged.filter { foundMap[$0] != nil }
        }
        publish(liveOrder.compactMap { foundMap[$0] }, captureImages: captureImages)
    }

    private func publish(_ refreshedItems: [ManagedMenuBarItem], captureImages: Bool) {
        let unchanged = items.count == refreshedItems.count && zip(items, refreshedItems).allSatisfy { old, new in
            old.id == new.id && old.title == new.title && old.applicationName == new.applicationName &&
            old.help == new.help && old.originalPosition == new.originalPosition && old.size == new.size &&
            old.positionSettable == new.positionSettable && old.ownerPID == new.ownerPID && old.windowID == new.windowID &&
            ((old.element == nil && new.element == nil) || (old.element != nil && new.element != nil && CFEqual(old.element!, new.element!)))
        }
        if !unchanged { items = refreshedItems }
        if items.contains(where: { visibilityModes[$0.id] == nil }) {
            var updated = visibilityModes
            for item in items where updated[item.id] == nil { updated[item.id] = .visible }
            visibilityModes = updated
        }
        #if DEBUG
        dumpMenuBarDebugState()
        #endif
        persistLayout()
        if captureImages { updateImages() }
        if !unchanged, isAggregationPanelVisible { displayBarController?.reposition(position: displayBarPosition, keepAnchor: true) }

        let safeTop = NSScreen.screens.map(\.safeAreaInsets.top).max() ?? 0
        let warning = safeTop > 0 ? L10n.tr("notch.or.safe.area.detected.top.inset.pt", "\(Int(safeTop))") : L10n.tr("no.notch.safe.area.detected")
        if notchWarning != warning { notchWarning = warning }
    }

    private func updateImages() {
        let targets: [ManagedMenuBarItem]
        switch refreshPolicy.icons {
        case .none: return
        case .hidden: targets = aggregateItems
        case .all: targets = items
        }
        iconCapture.update(targets) { [weak self] images in
            guard let self, !images.isEmpty || !self.itemImages.isEmpty else { return }
            self.itemImages = images
            if self.isAggregationPanelVisible { self.displayBarController?.reposition(position: self.displayBarPosition, keepAnchor: true) }
        }
    }

    func hide(_ item: ManagedMenuBarItem) {
        setVisibilityMode(.hidden, for: item)
    }

    func show(_ item: ManagedMenuBarItem) {
        setVisibilityMode(.visible, for: item)
    }

    func visibilityMode(for item: ManagedMenuBarItem) -> MenuBarVisibilityMode {
        item.canHide ? visibilityModes[item.id] ?? .visible : .visible
    }

    var orderedItems: [ManagedMenuBarItem] {
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ids = liveOrder.isEmpty ? orderedItemIDs.filter { byID[$0] != nil } : liveOrder
        return MenuBarLayoutPolicy.ordered(ids, modes: visibilityModes).compactMap { byID[$0] }
    }

    var aggregationUsesDarkBackground: Bool {
        var light: CGFloat = 0
        var count: CGFloat = 0
        for item in aggregateItems {
            guard let image = itemImages[item.id]?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
            let bitmap = NSBitmapImageRep(cgImage: image)
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: max(1, bitmap.pixelsHigh / 8)) {
                for x in stride(from: 0, to: bitmap.pixelsWide, by: max(1, bitmap.pixelsWide / 12)) {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.alphaComponent > 0.5 else { continue }
                    light += color.redComponent * 0.2126 + color.greenComponent * 0.7152 + color.blueComponent * 0.0722
                    count += 1
                }
            }
        }
        return count > 0 && light / count > 0.55
    }

    var aggregateItems: [ManagedMenuBarItem] {
        orderedItems.filter { $0.canHide && visibilityMode(for: $0) == .hidden }
    }

    var hiddenItems: [ManagedMenuBarItem] {
        orderedItems.filter { $0.canHide && visibilityMode(for: $0) != .visible }
    }

    func setVisibilityMode(_ mode: MenuBarVisibilityMode, for item: ManagedMenuBarItem) {
        guard AXIsProcessTrusted() else {
            errorMessage = L10n.tr("grant.taio.accessibility.access.before.hiding.icons")
            return
        }
        guard item.canHide || mode == .visible else {
            errorMessage = L10n.tr("macos.prevents.moving.or.hiding", "\(item.title)")
            return
        }
        editedItemID = item.id
        layoutRevision += 1
        consecutiveFailures = 0
        visibilityModes[item.id] = mode
        persistLayout()
        requestLayoutUpdate()
    }

    private static var browserProtected: Bool {
        MenuBarPointerPolicy.deferMaintenance(frontmost: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }

    private func frontmostChanged() {
        if retriedMissingBoundary { workspaceChanged() }
        if Self.browserProtected {
            guard isApplyingLayout || waitingForInput else { return }
            layoutTask?.cancel()
            _ = deferForBrowser()
        } else {
            guard deferredForBrowser else { return }
            deferredForBrowser = false
            needsReconcile = true
            drift.reset()
        }
        scheduleRefresh()
    }

    private func deferForBrowser() -> Bool {
        guard Self.browserProtected else {
            deferredForBrowser = false
            return false
        }
        deferredForBrowser = true
        needsReconcile = false
        waitingForInput = false
        let placementDelay = nextPlacementAttempt.timeIntervalSinceNow
        pendingDelay = placementDelay > 0 ? max(0.18, placementDelay) : nil
        drift.reset()
        if supervisionStatus != L10n.tr("restoring.saved.order.after.leaving.browser") {
            supervisionStatus = L10n.tr("restoring.saved.order.after.leaving.browser")
        }
        return true
    }

    private func applyLayout() {
        guard !longCaptureInteraction else { return }
        guard !isAggregationPanelVisible, activationTask == nil, !layoutDragActive, !isApplyingLayout, !isMovingItems, !isTerminating, temporaryItemID == nil else { return }
        guard AXIsProcessTrusted() else {
            urgentReconcile = false
            restoringItem = false
            needsReconcile = false
            supervisionStatus = L10n.tr("waiting.for.accessibility")
            return
        }
        guard !deferForBrowser() else { return }
        if !urgentReconcile && inputMonitor == nil {
            needsReconcile = false
            restoringItem = false
            supervisionStatus = L10n.tr("mouse.activity.unavailable.skipped.move")
            return
        }
        guard (monitorEnabled || urgentReconcile || restoringItem), !sessionSuspended, (urgentReconcile || MenuBarInteraction.shared.isIdle),
              NSEvent.pressedMouseButtons == 0, MenuBarInteraction.shared.modifierFlags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty,
              !hasBlockingMenu() else {
            needsReconcile = true
            let remaining = MenuBarInteraction.shared.remainingIdleDelay
            waitingForInput = !urgentReconcile && remaining > 0
            pendingDelay = waitingForInput ? max(0.15, remaining) : 1
            nextAttempt = .distantPast
            if supervisionStatus != L10n.tr("waiting.for.idle.time.to.arrange") { supervisionStatus = L10n.tr("waiting.for.idle.time.to.arrange") }
            return
        }
        drift.reset()
        let revision = layoutRevision
        let isUserRequest = urgentReconcile || restoringItem
        let inputRevision = MenuBarInteraction.shared.revision
        isApplyingLayout = true
        scheduleRefresh()
        needsReconcile = false
        layoutTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isApplyingLayout = false
                if revision == self.layoutRevision { self.restoringItem = false }
                self.scheduleRefresh()
            }
            guard !Task.isCancelled, revision == self.layoutRevision else { return }
            let started = ProcessInfo.processInfo.systemUptime
            if let edited = self.editedItemID {
                self.refresh(captureImages: false)
                if let boundary = self.currentBoundary?.frame,
                   let item = self.items.first(where: { $0.id == edited }),
                   let frame = item.frame {
                    if let move = MenuBarLayoutPolicy.editedItemMove(edited, entries: self.layoutEntries, boundary: boundary) {
                        self.isMovingItems = true
                        await Self.performDrag(MenuBarDragOperation(start: frame.center, end: move.target, pid: item.ownerPID, windowID: item.windowID), inputRevision: inputRevision)
                        self.isMovingItems = false
                        if let id = item.windowID {
                            _ = await MenuBarWindowQuery.waitForMove(id, owner: item.ownerPID, from: frame.midX)
                        }
                    }
                    self.refresh(captureImages: false)
                    guard !Task.isCancelled, revision == self.layoutRevision else { return }
                    if self.updateDivider() {
                        self.editedItemID = nil
                        return
                    }
                    if !self.layoutHasDrifted() {
                        self.finishReconciliation(since: started, path: "single-item")
                        return
                    }
                    // A fast-path miss is not permission to escalate the gesture.
                    // Re-read expanded geometry on a later idle pass instead.
                    self.urgentReconcile = false
                    self.editedItemID = nil
                    self.needsReconcile = true
                    self.nextAttempt = Date().addingTimeInterval(2)
                    self.supervisionStatus = L10n.tr("rechecking.when.menu.bar.settles")
                    return
                }
            }
            self.supervisionStatus = L10n.tr("arranging.menu.bar")
            // The next iteration already refreshes after each move. Only
            // re-read at exit if the last gesture has not been checked yet.
            var needsReadback = false
            defer {
                self.isMovingItems = false
                if needsReadback, !self.isTerminating, !self.sessionSuspended, !self.longCaptureInteraction,
                   !Task.isCancelled, revision == self.layoutRevision {
                    self.refresh(captureImages: false)
                    if !self.updateDivider(), !self.layoutHasDrifted() {
                        self.finishReconciliation(since: started, path: "reconciled")
                    }
                }
            }
            var attemptedDivider = false
            var failed = Set<String>()
            var attempted = Set<String>()
            var madeProgress = false
            for _ in 0..<4 {
                guard !self.deferForBrowser() else { return }
                if Task.isCancelled || self.layoutDragActive || self.isTerminating || self.sessionSuspended || (!self.monitorEnabled && !isUserRequest) || revision != self.layoutRevision || MenuBarInteraction.shared.revision != inputRevision || !MenuBarInteraction.shared.modifierFlags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty || NSEvent.pressedMouseButtons != 0 {
                    self.needsReconcile = true
                    self.nextAttempt = Date().addingTimeInterval(2)
                    self.supervisionStatus = L10n.tr("paused.until.idle")
                    return
                }
                self.refresh(captureImages: false)
                guard let boundary = self.currentBoundary?.frame else { break }
                needsReadback = false
                if self.updateDivider() { return }
                let fixed = self.fixedFrames
                let entries = self.layoutEntries
                let firstFixed = fixed.filter { $0.minX >= 0 }.map(\.minX).min()
                let dividerTarget: CGPoint?
                if let firstFixed, boundary.midX > firstFixed {
                    dividerTarget = CGPoint(x: firstFixed - 2, y: boundary.midY)
                } else {
                    dividerTarget = MenuBarLayoutPolicy.dividerInsertionTarget(entries, boundary: boundary, fixed: fixed)
                }
                if !attemptedDivider, let dividerTarget, let boundaryWindow = self.currentBoundary {
                    attemptedDivider = true
                    needsReadback = true
                    self.isMovingItems = true
                    await Self.performDrag(MenuBarDragOperation(start: boundary.center, end: dividerTarget, pid: ProcessInfo.processInfo.processIdentifier, windowID: boundaryWindow.windowID), inputRevision: inputRevision)
                    self.isMovingItems = false
                    // Never depend on the divider being draggable. Re-read
                    // everything and fall back to individual moves on failure.
                    if await MenuBarWindowQuery.waitForMove(boundaryWindow.windowID,
                        owner: ProcessInfo.processInfo.processIdentifier, from: boundary.midX) {
                        madeProgress = true
                    }
                    continue
                }
                let move = MenuBarLayoutPolicy.nextMove(entries, boundary: boundary, skipping: failed)
                let next = move.flatMap { move in self.items.first(where: { $0.id == move.id && $0.windowID != nil }).map { ($0, move.target) } }
                guard let (item, target) = next, let frame = item.frame else {
                    guard revision == self.layoutRevision, !self.layoutHasDrifted() else { break }
                    self.finishReconciliation(since: started, path: "reconciled")
                    return
                }
                let signature = "\(item.id):\(Int(frame.minX)):\(Int(target.x))"
                guard attempted.insert(signature).inserted else {
                    failed.insert(item.id)
                    continue
                }
                needsReadback = true
                self.isMovingItems = true
                await Self.performDrag(MenuBarDragOperation(start: frame.center, end: target, pid: item.ownerPID, windowID: item.windowID), inputRevision: inputRevision)
                self.isMovingItems = false
                guard let window = item.windowID,
                      await MenuBarWindowQuery.waitForMove(window, owner: item.ownerPID, from: frame.midX) else {
                    failed.insert(item.id)
                    continue
                }
                madeProgress = true
            }
            if Task.isCancelled || revision != self.layoutRevision || (!isUserRequest && !MenuBarInteraction.shared.isIdle) {
                self.needsReconcile = true
                self.nextAttempt = Date().addingTimeInterval(2)
                self.supervisionStatus = L10n.tr("paused.until.idle")
                return
            }
            if madeProgress {
                self.urgentReconcile = false
                self.needsReconcile = true
                self.consecutiveFailures = 0
                self.nextAttempt = .distantPast
                self.pendingDelay = 0.2
                self.supervisionStatus = L10n.tr("partial.update.rechecking.when.idle")
                return
            }
            // Do not spin or continuously steal the pointer when macOS refuses a move.
            self.urgentReconcile = false
            self.consecutiveFailures += 1
            let delay = MenuBarRetryPolicy.delay(failures: self.consecutiveFailures)
            self.supervisionStatus = L10n.tr("some.moves.failed.retrying.when.idle.after.at", "\(Int(delay))")
            self.nextAttempt = Date().addingTimeInterval(delay)
            self.needsReconcile = true
        }
    }

    private func finishReconciliation(since start: TimeInterval, path: String) {
        needsReconcile = false
        urgentReconcile = false
        editedItemID = nil
        consecutiveFailures = 0
        nextAttempt = .distantPast
        pendingDelay = nil
        supervisionStatus = L10n.tr("layout.synced")
        #if DEBUG
        let milliseconds = Int((ProcessInfo.processInfo.systemUptime - start) * 1_000)
        try? "\(path): \(milliseconds) ms".write(toFile: "/private/tmp/taio-ibar-duration.txt", atomically: true, encoding: .utf8)
        #endif
    }

    func beginLayoutDrag() {
        layoutDragActive = true
        pauseLayoutForInteraction()
        scheduleRefresh()
        layoutDragEndTimer?.invalidate()
        layoutDragEndTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                if NSEvent.pressedMouseButtons == 0 { self?.endLayoutDrag() }
            }
        }
    }

    func endLayoutDrag() {
        layoutDragEndTimer?.invalidate()
        layoutDragEndTimer = nil
        layoutDragActive = false
        scheduleRefresh()
    }

    func move(_ item: ManagedMenuBarItem, direction: Int) {
        let group = orderedItems.filter { $0.canHide && visibilityMode(for: $0) == visibilityMode(for: item) }
        guard item.canHide, let index = group.firstIndex(where: { $0.id == item.id }),
              group.indices.contains(index + direction) else { return }
        reorder(item.id, relativeTo: group[index + direction].id, after: direction > 0)
    }

    func reorder(_ sourceID: String, relativeTo targetID: String, after: Bool) {
        guard let source = items.first(where: { $0.id == sourceID }),
              let target = items.first(where: { $0.id == targetID }),
              source.canHide, target.canHide,
              visibilityMode(for: source) == visibilityMode(for: target) else { return }
        editedItemID = sourceID
        orderedItemIDs = MenuBarLayoutPolicy.reordered(orderedItemIDs, moving: sourceID, relativeTo: targetID, after: after, modes: visibilityModes)
        layoutRevision += 1
        consecutiveFailures = 0
        persistLayout()
        requestLayoutUpdate()
    }

    func resetLayout() {
        guard !isApplyingLayout, !isMovingItems else { errorMessage = L10n.tr("wait.for.sorting.to.finish.before.resetting"); return }
        layoutRevision += 1
        consecutiveFailures = 0
        visibilityModes.removeAll()
        boundaryItem?.length = 20
        persistLayout()
        editedItemID = nil
        requestLayoutUpdate()
    }

    func showAll() {
        resetLayout()
    }

    func activate(_ item: ManagedMenuBarItem) {
        guard activationTask == nil, !sessionSuspended, !longCaptureInteraction else { return }
        pauseLayoutForInteraction()
        activationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.activationTask = nil; self.scheduleRefresh() }
            // Let an in-flight drag release the mouse before activating the user's item.
            let deadline = ContinuousClock.now + .seconds(2)
            while self.isMovingItems || self.isApplyingLayout {
                guard ContinuousClock.now < deadline else {
                    self.errorMessage = L10n.tr("finishing.layout.click.again.shortly")
                    return
                }
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
            }
            await self.activateWhenIdle(item)
        }
        scheduleRefresh()
    }

    private func pauseLayoutForInteraction() {
        layoutTask?.cancel()
        waitingForInput = false
        pendingDelay = nil
        drift.reset()
        layoutRevision += 1
        nextAttempt = Date().addingTimeInterval(2)
        needsReconcile = true
    }

    private func activateWhenIdle(_ item: ManagedMenuBarItem) async {
        guard AXIsProcessTrusted(), let id = item.windowID, let frame = MenuBarWindowQuery.frame(for: id, owner: item.ownerPID) else {
            errorMessage = L10n.tr("item.quit.or.access.unavailable.refresh.and.retry"); return
        }
        guard !Task.isCancelled, !sessionSuspended, !longCaptureInteraction else { return }
        guard MenuBarRetryPolicy.isActiveBar(frame) else {
            errorMessage = L10n.tr("waiting.for.menu.bar.layout")
            return
        }
        returnTask?.cancel()
        hideAggregationPanel()
        temporaryItemID = item.id
        if let windows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            currentBoundary = boundaryWindow(in: windows)
        } else { currentBoundary = nil }
        if self.visibilityMode(for: item) != .visible, let boundary = self.currentBoundary?.frame {
            let inputRevision = MenuBarInteraction.shared.revision
            self.isMovingItems = true
            await Self.performDrag(MenuBarDragOperation(start: frame.center, end: CGPoint(x: boundary.maxX + 4, y: frame.midY), pid: item.ownerPID, windowID: id), inputRevision: inputRevision, explicitActivation: true)
            self.isMovingItems = false
            try? await Task.sleep(for: .milliseconds(180))
        }
        if !Task.isCancelled, !longCaptureInteraction, !sessionSuspended,
           let live = MenuBarWindowQuery.frame(for: id, owner: item.ownerPID), live.minX >= 0 {
            let pressed = (try? await BackgroundWork.run {
                MenuBarAccessibilityReader.pressItem(pid: item.ownerPID, frame: live)
            }) ?? false
            if !pressed, !Task.isCancelled, !longCaptureInteraction, !sessionSuspended,
               let latest = MenuBarWindowQuery.frame(for: id, owner: item.ownerPID),
               MenuBarRetryPolicy.matchesSource(latest, expectedCenter: live.center) {
                await Self.performClick(at: latest.center, pid: item.ownerPID, windowID: id)
            }
        } else { self.errorMessage = L10n.tr("could.not.expand.icon.retry") }
        guard !isTerminating else { return }
        self.returnTask = Task { @MainActor [weak self] in
            // Wait until the user's menu interaction has ended before returning the icon.
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            while let self, self.sessionSuspended || self.longCaptureInteraction || self.hasBlockingMenu(owner: item.ownerPID) {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
            guard let self else { return }
            self.temporaryItemID = nil
            self.restoringItem = self.visibilityMode(for: item) != .visible
            if self.restoringItem { self.editedItemID = item.id }
            self.needsReconcile = true
            self.nextAttempt = .distantPast
            self.scheduleRefresh()
        }
    }

    private func hasBlockingMenu(owner: pid_t? = nil) -> Bool {
        let owners = owner.map { Set([$0]) } ?? Set(items.map(\.ownerPID))
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains {
            guard let pid = ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  owners.contains(pid), let layer = ($0[kCGWindowLayer as String] as? NSNumber)?.intValue else { return false }
            return MenuBarRetryPolicy.isPopupMenu(layer: layer)
        }
    }

    func showAggregationPanel() {
        guard !sessionSuspended, !longCaptureInteraction else { return }
        if isAggregationPanelVisible { hideAggregationPanel(); return }
        hoverTask?.cancel()
        hoverTask = nil
        pauseLayoutForInteraction()
        isAggregationPanelVisible = true
        refresh()
        if displayBarController == nil { displayBarController = MenuBarDisplayBarController(store: self) }
        displayBarController?.show(position: displayBarPosition)
        scheduleRefresh()
    }

    func hideAggregationPanel() {
        isAggregationPanelVisible = false
        displayBarController?.hide()
        scheduleRefresh()
    }

    func showDisplayBar() { if !isAggregationPanelVisible { showAggregationPanel() } }
    func hideDisplayBar() { hideAggregationPanel() }

    func applicationIcon(for item: ManagedMenuBarItem) -> NSImage? {
        NSRunningApplication(processIdentifier: item.ownerPID)?.icon
    }

    private func applicationMenuRightEdge() -> CGFloat? {
        guard let application = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = application.processIdentifier
        if let cachedMenuEdge, cachedMenuEdge.pid == pid, Date().timeIntervalSince(cachedMenuEdge.date) < 2 {
            return cachedMenuEdge.edge
        }
        if menuEdgeTask == nil {
            menuEdgeTask = Task { [weak self] in
                let edge: CGFloat?
                do {
                    if let value: [CGFloat] = try await AXWorker.read(.menuEdge(pid)) { edge = value.first }
                    else { edge = try await BackgroundWork.run { MenuBarAccessibilityReader.menuRightEdge(pid: pid) } }
                } catch { edge = nil }
                guard let self, !Task.isCancelled else { return }
                self.cachedMenuEdge = (pid, edge, Date())
                self.menuEdgeTask = nil
            }
        }
        return cachedMenuEdge?.pid == pid ? cachedMenuEdge?.edge : nil
    }

    private func persistLayout() {
        // Array and dictionary snapshots share storage until edited. Neither
        // encoding nor a preferences write is needed for changing coordinates.
        if savedModes != visibilityModes, let data = try? JSONEncoder().encode(visibilityModes) {
            UserDefaults.standard.set(data, forKey: visibilityKey)
            savedModes = visibilityModes
        }
        if savedOrder != orderedItemIDs {
            UserDefaults.standard.set(orderedItemIDs, forKey: orderKey)
            savedOrder = orderedItemIDs
        }
    }

    #if DEBUG
    private func dumpMenuBarDebugState() {
        let boundary = currentBoundary?.frame
        let status: [String: Any] = ["status": supervisionStatus, "moving": isMovingItems, "layoutRunning": isApplyingLayout, "trusted": AXIsProcessTrusted(), "boundaryX": boundary?.minX ?? -9999, "boundaryWidth": boundary?.width ?? 0, "menuBarThickness": NSStatusBar.system.thickness, "modifiers": MenuBarInteraction.shared.modifierFlags.rawValue]
        if let data = try? JSONSerialization.data(withJSONObject: status) { try? data.write(to: URL(fileURLWithPath: "/private/tmp/taio-ibar-status.json"), options: .atomic) }
        let payload = items.map { item -> [String: Any] in
            let frame = item.frame
            return [
                "id": item.id,
                "title": item.title,
                "app": item.applicationName,
                "mode": visibilityMode(for: item).rawValue,
                "x": frame?.minX ?? -9999,
                "width": frame?.width ?? 0
            ]
        }
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: "/private/tmp/taio-menubar-debug.json"))
        }
    }
    #endif

    private func stableMenuBarIdentifier(ownerPID: pid_t, ownerName: String, title: String) -> String {
        let legacy = "\(ownerName.trimmingCharacters(in: .whitespacesAndNewlines))|\(title)"
        let bundle = NSRunningApplication(processIdentifier: ownerPID)?.bundleIdentifier ?? ownerName
        let identity = "\(bundle)|\(title)"
        if identity != legacy, visibilityModes[identity] == nil, let old = visibilityModes[legacy] {
            visibilityModes[identity] = old
            if let index = orderedItemIDs.firstIndex(of: legacy) { orderedItemIDs[index] = identity }
            visibilityModes[legacy] = nil
        }
        return identity
    }

    private func discoverViaAccessibility() -> [ManagedMenuBarItem] {
        guard AXIsProcessTrusted() else { return [] }
        if accessibilityTask == nil, Date().timeIntervalSince(lastAccessibilityRead) >= 5 {
            lastAccessibilityRead = Date()
            let applications = NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy != .prohibited }
                .map { MenuBarAccessibilityReader.Application(pid: $0.processIdentifier, name: $0.localizedName ?? $0.bundleIdentifier ?? "PID \($0.processIdentifier)") }
            accessibilityTask = Task { [weak self] in
                let result: [MenuBarAccessibilityReader.Item]?
                do {
                    if let items: [MenuBarAccessibilityReader.Item] = try await AXWorker.read(.menuItems(applications)) {
                        result = items
                    } else { result = try await BackgroundWork.run { try MenuBarAccessibilityReader.items(in: applications) } }
                } catch { result = nil }
                guard let self, !Task.isCancelled else { return }
                self.accessibilityItems = result ?? []
                self.accessibilityTask = nil
                if self.refreshPolicy.interval != nil { self.refresh(captureImages: false) }
            }
        }
        guard Date().timeIntervalSince(lastAccessibilityRead) <= 10 else { return [] }
        return accessibilityItems.compactMap { item in
            guard ownerFilter.includes(item.pid, hasLiveWindow: false) else { return nil }
            return ManagedMenuBarItem(
                id: stableMenuBarIdentifier(ownerPID: item.pid, ownerName: item.applicationName, title: item.identityTitle),
                title: item.title, applicationName: item.applicationName, help: item.help,
                originalPosition: item.position, size: item.size, positionSettable: true, ownerPID: item.pid,
                windowID: windowID(pid: item.pid, frame: item.position.flatMap { point in item.size.map { CGRect(origin: point, size: $0) } }),
                element: nil)
        }
    }

    private func windowID(pid: pid_t, frame: CGRect?) -> CGWindowID? {
        guard let frame,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let candidates = windows.compactMap { entry -> (CGWindowID, CGRect)? in
            guard let owner = entry[kCGWindowOwnerPID as String] as? NSNumber,
                  owner.int32Value == pid,
                  let rawBounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: rawBounds),
                  let number = entry[kCGWindowNumber as String] as? NSNumber else { return nil }
            return (CGWindowID(number.uint32Value), bounds)
        }
        return candidates.min { lhs, rhs in
            matchDistance(lhs.1, frame) < matchDistance(rhs.1, frame)
        }.flatMap { matchDistance($0.1, frame) < 12 ? $0.0 : nil }
    }

    private func updateSpacer() {
        if gapWidth <= 0 {
            if let spacerItem { NSStatusBar.system.removeStatusItem(spacerItem) }
            spacerItem = nil
            return
        }
        if spacerItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: CGFloat(gapWidth))
            item.button?.title = ""
            item.button?.image = NSImage(size: .zero)
            item.button?.isEnabled = false
            spacerItem = item
        } else {
            spacerItem?.length = CGFloat(gapWidth)
        }
    }

    nonisolated private static func performDrag(_ operation: MenuBarDragOperation, inputRevision: UInt64, explicitActivation: Bool = false) async {
        let menuBarHeight = await MainActor.run { NSStatusBar.system.thickness }
        // Reject a stale move before temporarily detaching the user's pointer.
        guard !Task.isCancelled, let id = operation.windowID,
              let liveFrame = MenuBarWindowQuery.frame(for: id, owner: operation.pid),
              MenuBarRetryPolicy.matchesSource(liveFrame, expectedCenter: operation.start),
              let source = MenuBarMouseEvents.source() else { return }
        let y = MenuBarRetryPolicy.interactionFrame(liveFrame, menuBarHeight: menuBarHeight).midY
        let anchor = CGPoint(x: 16_000, y: y)
        let destination = CGPoint(x: operation.end.x, y: y)
        guard let down = MenuBarMouseEvents.make(.leftMouseDown, at: anchor, source: source, windowID: operation.windowID, pid: operation.pid),
              let drag = MenuBarMouseEvents.make(.leftMouseDragged, at: destination, source: source, windowID: operation.windowID, pid: operation.pid),
              let up = MenuBarMouseEvents.make(.leftMouseUp, at: destination, source: source, windowID: operation.windowID, pid: operation.pid) else { return }
        assert(down.flags.contains(.maskCommand) && drag.flags.contains(.maskCommand) && up.flags.contains(.maskCommand))
        // Check again after every suspension and geometry lookup. Only a
        // direct request to open a hidden menu can bypass browser protection.
        let allowed = await MainActor.run {
            NSEvent.pressedMouseButtons == 0 && (explicitActivation || !browserProtected)
        }
        guard allowed, !Task.isCancelled, MenuBarInteraction.shared.revision == inputRevision,
              let savedLocation = CGEvent(source: nil)?.location else { return }
        let initialTravel = MenuBarInteraction.shared.pointerTravel
        guard CGAssociateMouseAndMouseCursorPosition(0) == .success else { return }
        defer {
            let travel = MenuBarInteraction.shared.pointerTravel
            let delta = CGPoint(x: travel.x - initialTravel.x, y: travel.y - initialTravel.y)
            if let target = MenuBarPointerPolicy.restoration(origin: savedLocation, delta: delta, current: CGEvent(source: nil)?.location) {
                CGWarpMouseCursorPosition(target)
            }
            CGAssociateMouseAndMouseCursorPosition(1)
        }
        down.post(tap: .cghidEventTap)
        drag.post(tap: .cghidEventTap)
        for _ in 0..<12 {
            if Task.isCancelled || MenuBarInteraction.shared.revision != inputRevision { break }
            down.postToPid(operation.pid)
            usleep(8_000)
            drag.postToPid(operation.pid)
            usleep(8_000)
            guard let frame = MenuBarWindowQuery.frame(for: id, owner: operation.pid),
                  abs(frame.midX - operation.start.x) <= 1 else { break }
        }
        // Pair the PID-directed down events as well as the session delivery.
        up.postToPid(operation.pid)
        up.post(tap: .cghidEventTap)
        usleep(8_000)
        #if DEBUG
        let diagnostic = "window=\(id) pid=\(operation.pid) command=\(down.flags.contains(.maskCommand)) start=\(operation.start) end=\(operation.end) eventY=\(y) cancelled=\(Task.isCancelled) inputChanged=\(MenuBarInteraction.shared.revision != inputRevision) after=\(String(describing: MenuBarWindowQuery.frame(for: id, owner: operation.pid)))"
        try? diagnostic.write(toFile: "/private/tmp/taio-ibar-drag.txt", atomically: true, encoding: .utf8)
        #endif
    }

    nonisolated private static func performClick(at point: CGPoint, pid: pid_t, windowID: CGWindowID) async {
        guard let source = MenuBarMouseEvents.source() else { return }
        let menuBarHeight = await MainActor.run { NSStatusBar.system.thickness }
        let point = CGPoint(x: point.x, y: min(point.y, menuBarHeight / 2))
        // The AXPress fallback is scoped to this verified status window.
        // Never warp the system pointer or click through to the application below.
        guard !Task.isCancelled,
              let frame = MenuBarWindowQuery.frame(for: windowID, owner: pid), frame.contains(point),
              let down = MenuBarMouseEvents.make(.leftMouseDown, at: point, source: source, windowID: windowID, pid: pid, command: false),
              let up = MenuBarMouseEvents.make(.leftMouseUp, at: point, source: source, windowID: windowID, pid: pid, command: false) else { return }
        down.postToPid(pid)
        up.postToPid(pid)
    }

    private func systemMenuBarHeight(for screen: NSScreen) -> CGFloat {
        let visibleHeight = max(0, screen.frame.maxY - screen.visibleFrame.maxY)
        return max(NSStatusBar.system.thickness, visibleHeight, screen.safeAreaInsets.top)
    }

    private func matchDistance(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        abs(lhs.midX - rhs.midX) + abs(lhs.midY - rhs.midY) + abs(lhs.width - rhs.width) * 0.5 + abs(lhs.height - rhs.height) * 0.5
    }

}

private extension ManagedMenuBarItem {
    var frame: CGRect? {
        guard let originalPosition, let size else { return nil }
        return CGRect(origin: originalPosition, size: size)
    }
}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
