#if TAIO_CAPTURE_ISOLATION
import AppKit
import SwiftUI

/// Add exactly one module to the known capture-only baseline. Keep this out of
/// the normal app entry and do not change the user's module preferences.
@MainActor
private final class CaptureIsolationModule: ObservableObject {
    #if TAIO_CAPTURE_WITH_FINDER
    private let finder = FinderContextController()
    let description = L10n.tr("only.extra.module.loaded.finder.fallback.menu")
    #elseif TAIO_CAPTURE_WITH_IBAR
    private let iBar = MenuBarManagerStore()
    let description = L10n.tr("only.extra.module.loaded.ibar")
    #elseif TAIO_CAPTURE_WITH_ITAB
    private let iTab = ITabController()
    let description = L10n.tr("only.extra.module.loaded.itab")
    #elseif TAIO_CAPTURE_WITH_CLIPBOARD
    let clipboard = ClipboardStore()
    let description = L10n.tr("only.extra.module.loaded.clipboard")
    #elseif TAIO_CAPTURE_WITH_DOCK
    private let dock = WindowManagerStore()
    let description = L10n.tr("only.extra.module.loaded.idock")
    #elseif TAIO_CAPTURE_WITH_FLYKEY
    private let flyKey = FlyKeyController()
    let description = L10n.tr("only.extra.module.loaded.flykey")
    #else
    let description = L10n.tr("only.capture.recording.and.permission.status.loaded")
    #endif

    func connect(to capture: CaptureCoordinator) {
        #if TAIO_CAPTURE_WITH_FINDER
        finder.onScreenshot = { [weak capture] in capture?.begin(record: false) }
        #elseif TAIO_CAPTURE_WITH_IBAR
        capture.onLongCaptureStateChange = { [weak iBar] active in iBar?.setLongCaptureInteraction(active) }
        #endif
    }
}

/// Separate build entry: never constructs TAIOAppServices or any unrelated
/// global input controller. This is diagnostic, not the full product app.
@MainActor
private final class CaptureIsolationDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns") {
            NSApp.applicationIconImage = NSImage(contentsOf: url)
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct CaptureIsolationApp: App {
    @NSApplicationDelegateAdaptor(CaptureIsolationDelegate.self) private var delegate
    @StateObject private var capture = CaptureCoordinator()
    @StateObject private var permissions = PermissionCenter()
    @StateObject private var module = CaptureIsolationModule()
    var body: some Scene {
        Window(L10n.tr("taio.capture.isolation"), id: "capture-isolation") {
            VStack(spacing: 0) {
                Text(L10n.tr("capture.test", "\(module.description)"))
                    .font(.callout).padding(10).frame(maxWidth: .infinity)
                    .background(.yellow.opacity(0.15))
                #if TAIO_CAPTURE_WITH_CLIPBOARD
                ClipboardIsolationControls(store: module.clipboard)
                #endif
                ScreenshotView()
            }
            .environmentObject(capture)
            .environmentObject(capture.screenshots)
            .environmentObject(permissions)
            .frame(minWidth: 980, minHeight: 660)
            .onAppear { module.connect(to: capture) }
        }
        .defaultLaunchBehavior(.presented)
        .restorationBehavior(.disabled)
    }
}

#if TAIO_CAPTURE_WITH_CLIPBOARD
private struct ClipboardIsolationControls: View {
    @ObservedObject var store: ClipboardStore
    var body: some View {
        HStack {
            Text(store.quickPanelShortcutStatus)
            Text(L10n.tr("shortcut.callback", "\(store.quickPanelShortcutPressCount)"))
            Button(L10n.tr("open.clipboard.panel")) { store.showQuickPanel() }
        }
        .padding(8)
    }
}
#endif
#endif
