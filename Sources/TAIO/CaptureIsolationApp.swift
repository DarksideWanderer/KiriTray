#if TAIO_CAPTURE_ISOLATION
import AppKit
import SwiftUI

/// Add exactly one module to the known capture-only baseline. Keep this out of
/// the normal app entry and do not change the user's module preferences.
@MainActor
private final class CaptureIsolationModule: ObservableObject {
    #if TAIO_CAPTURE_WITH_FINDER
    private let finder = FinderContextController()
    let description = "本次额外加载：Finder 备用右键模块。其他模块未启动。"
    #elseif TAIO_CAPTURE_WITH_IBAR
    private let iBar = MenuBarManagerStore()
    let description = "本次额外加载：iBar 模块。其他模块未启动。"
    #elseif TAIO_CAPTURE_WITH_ITAB
    private let iTab = ITabController()
    let description = "本次额外加载：iTab 模块。其他模块未启动。"
    #elseif TAIO_CAPTURE_WITH_CLIPBOARD
    let clipboard = ClipboardStore()
    let description = "本次额外加载：剪贴板模块。其他模块未启动。"
    #elseif TAIO_CAPTURE_WITH_DOCK
    private let dock = WindowManagerStore()
    let description = "本次额外加载：iDock 模块。其他模块未启动。"
    #elseif TAIO_CAPTURE_WITH_FLYKEY
    private let flyKey = FlyKeyController()
    let description = "本次额外加载：FlyKey 模块。其他模块未启动。"
    #else
    let description = "仅加载截图、录屏与权限状态。其他模块未启动。"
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
        Window("TAIO 截图隔离验证", id: "capture-isolation") {
            VStack(spacing: 0) {
                Text("截图隔离验证：\(module.description)")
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
            Text("快捷键回调：\(store.quickPanelShortcutPressCount)")
            Button("打开剪贴板面板") { store.showQuickPanel() }
        }
        .padding(8)
    }
}
#endif
#endif
