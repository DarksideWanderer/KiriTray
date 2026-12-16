import AppKit
import FinderSync

@objc(TAIOFinderSync)
final class TAIOFinderSync: FIFinderSync {
    private let defaults = UserDefaults(suiteName: FinderMenuConfiguration.suite)
    private var configuration: FinderMenuConfiguration?
    private var lastConfigurationData: Data?
    private var timer: Timer?
    private let actions = FinderMenuActionRegistry()

    override init() {
        super.init()
        let notifications = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                     NSWorkspace.didRenameVolumeNotification] {
            notifications.addObserver(self, selector: #selector(volumesChanged(_:)), name: name, object: nil)
        }
        reload()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.reload() }
    }

    deinit {
        timer?.invalidate()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc private func volumesChanged(_ notification: Notification) {
        guard let configuration, configuration.roots.contains("/Volumes") else { return }
        updateRoots(configuration)
    }

    private func updateRoots(_ value: FinderMenuConfiguration) {
        let mounts = value.roots.contains("/Volumes")
            ? FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
            : []
        let roots = value.watchedDirectories(mounts: mounts)
        let controller = FIFinderSyncController.default()
        if controller.directoryURLs != roots { controller.directoryURLs = roots }
    }

    private func reload() {
        guard let data = defaults?.data(forKey: FinderMenuConfiguration.key),
              data != lastConfigurationData,
              let value = try? JSONDecoder().decode(FinderMenuConfiguration.self, from: data) else { return }
        lastConfigurationData = data
        configuration = value
        updateRoots(value)
    }
    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        reload()
        guard let configuration, !configuration.roots.isEmpty,
              let target = FIFinderSyncController.default().targetedURL(), target.isFileURL else { return nil }
        let selected = menuKind == .contextualMenuForContainer ? [] : (FIFinderSyncController.default().selectedItemURLs() ?? []).filter(\.isFileURL)
        let directory: URL
        if menuKind == .contextualMenuForContainer { directory = target }
        else { directory = (try? target.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true ? target : target.deletingLastPathComponent() }
        // Keep one excess entry to signal overflow. Never act on a truncated selection.
        let request = FinderMenuRequest(token: configuration.token, action: "settings", directory: directory.path,
                                        selected: selected.prefix(FinderMenuRequest.maximumSelection + 1).map(\.path))
        return FinderContextMenu.make(context: request, configuration: configuration, target: self, selector: #selector(performAction(_:)), registry: actions)
    }
    @objc private func performAction(_ sender: NSMenuItem) {
        guard let request = actions.request(for: sender.tag), let url = request.callbackURL else {
            NSLog("KiriTray Finder action unavailable (tag=%ld)", sender.tag)
            return
        }
        let containingApp = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.arguments = ["--finder-action"]
        NSWorkspace.shared.open([url], withApplicationAt: containingApp, configuration: configuration) { _, error in
            if let error { NSLog("KiriTray Finder handoff failed (code=%ld)", (error as NSError).code) }
        }
    }
}
