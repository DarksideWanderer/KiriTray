import Combine

/// Services live independently of any window, including a cold Finder callback.
@MainActor
final class TAIOAppServices {
    static let shared = TAIOAppServices()
    let iTab = ITabController()
    let finderContext = FinderContextController()
    let systemMonitor = SystemMonitorService()
    let clipboard = ClipboardStore()
    let capture = CaptureCoordinator()
    let flyKey = FlyKeyController()
    let windowManager = WindowManagerStore()
    let menuBarManager = MenuBarManagerStore()
    let menuBarPreferences = MenuBarPreferences()
    private var modeObservation: AnyCancellable?
    private var hoverObservation: AnyCancellable?

    // First use may come from a Finder callback. Share the same instance with
    // its page so navigation never creates a second scan or archive queue.
    private(set) lazy var diskScanner = DiskScanner()
    private(set) lazy var applications = ApplicationsStore()
    private(set) lazy var archives = ArchiveStore()
    private(set) lazy var permissions = PermissionCenter()
    private(set) lazy var appOff = AppOffStore()

    private init() {
        modeObservation = menuBarPreferences.$displayMode.sink { [weak systemMonitor] mode in
            systemMonitor?.setMenuMode(mode)
        }
        if AppOffStore.automationRequested() { _ = appOff }
        hoverObservation = Publishers.CombineLatest4(capture.$busy, iTab.$visible, flyKey.$isPanelVisible,
                                                       menuBarManager.$isAggregationPanelVisible)
            .map { $0 || $1 || $2 || $3 }.removeDuplicates()
            .sink { [weak windowManager] in windowManager?.setHoverSuspended($0) }
        capture.onLongCaptureStateChange = { [weak menuBarManager] active in
            menuBarManager?.setLongCaptureInteraction(active)
        }
        finderContext.onScreenshot = { [weak capture] in capture?.begin(record: false) }
        finderContext.onScan = { [weak self] url in
            guard let self else { return }
            self.diskScanner.scan(url, bookmarks: self.finderContext.access.grants.map(\.bookmark))
            TAIOWindowLifecycle.shared.showMainWindow(section: .disk)
        }
        finderContext.onSettings = { TAIOWindowLifecycle.shared.showMainWindow(section: .finder) }
        windowManager.onActivateWindow = { [weak iTab] number, pid, currentDesktopOnly in
            iTab?.activateWindow(number: number, pid: pid, currentDesktopOnly: currentDesktopOnly)
        }
    }
}
