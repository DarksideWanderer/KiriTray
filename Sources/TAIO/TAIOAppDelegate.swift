import AppKit

@MainActor
final class TAIOAppDelegate: NSObject, NSApplicationDelegate {
    var finderController: FinderContextController? {
        didSet {
            guard let finderController else { return }
            let urls = pendingURLs; pendingURLs.removeAll()
            urls.forEach(finderController.handleURL)
        }
    }
    private var pendingURLs: [URL] = []
    func applicationWillFinishLaunching(_ notification: Notification) {
        if let icon = Bundle.main.url(forResource: "AppIcon", withExtension: "icns").flatMap(NSImage.init(contentsOf:)) {
            NSApp.applicationIconImage = icon
        }
        finderController = TAIOAppServices.shared.finderContext
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Let SwiftUI allocate the existing dashboard first. Its persisted
        // Item-N identity depends on the order in which status items are made.
        DispatchQueue.main.async {
            SoundStore.shared.readInventory = { mixer in
                try await WorkerRequest.audio(mixer, getpid()).call(limit: .seconds(16))
            }
            SoundStore.shared.activate()
            MixerStatusItem.shared.setVisible(UserDefaults.standard.object(forKey: MixerStatusItem.preferenceKey) as? Bool ?? true)
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) {
        WorkerSupervisor.shared.shutdown()
        TAIOAppServices.shared.clipboard.flushWrites()
        SoundStore.shared.shutdown()
        ClamshellSleepController.shared.applicationWillTerminate()
    }
    // URL handoff must not trigger SwiftUI's default reopen window behavior.
    // Explicit main-window entry points call TAIOWindowLifecycle instead.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if sender.isActive { TAIOWindowLifecycle.shared.showMainWindow() }
        return false
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "taio" && url.host == "finder" {
            if let finderController { finderController.handleURL(url) }
            else { pendingURLs.append(url) }
        }
    }
}
