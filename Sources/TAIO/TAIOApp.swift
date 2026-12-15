import SwiftUI

#if !TAIO_CAPTURE_ISOLATION
@main
struct TAIOApp: App {
    @NSApplicationDelegateAdaptor(TAIOAppDelegate.self) private var appDelegate
    private var services: TAIOAppServices { .shared }

    var body: some Scene {
        // Finder URL callbacks must reuse the main window rather than create a group member.
        Window("TAIO", id: "main") {
            ContentView(services: services)
                .background(TAIOWindowRegistration())
                .modifier(FinderErrorAlert(controller: services.finderContext))
                .frame(minWidth: 980, minHeight: 660)
        }
        .defaultLaunchBehavior(ProcessInfo.processInfo.arguments.contains(TAIOWindowLifecycle.finderLaunchArgument) ? .suppressed : .presented)
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) { }
            CommandMenu("TAIO") {
                Button("刷新系统数据") { services.systemMonitor.sample() }
                    .keyboardShortcut("r")
            }
        }

        MenuBarExtra {
            MenuBarDashboard { services.menuBarManager.showAggregationPanel() }
                .environmentObject(services.capture)
                .environmentObject(services.systemMonitor)
                .environmentObject(services.clipboard)
                .environmentObject(services.menuBarPreferences)
        } label: {
            MenuBarLabel(preferences: services.menuBarPreferences, monitor: services.systemMonitor)
                .modifier(TAIOWindowPresenter())
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .background(TAIOWindowRegistration(isMain: false))
                .environmentObject(services.capture)
                .environmentObject(services.clipboard)
                .environmentObject(services.permissions)
        }
    }
}

private struct FinderErrorAlert: ViewModifier {
    @ObservedObject var controller: FinderContextController

    func body(content: Content) -> some View {
        content.alert("超级右键", isPresented: Binding(
            get: { controller.errorMessage != nil }, set: { if !$0 { controller.errorMessage = nil } }
        )) {
            Button("关闭") { controller.errorMessage = nil }
            Button("打开 Finder 工具") { controller.onSettings?() }
        } message: { Text(controller.errorMessage ?? "") }
    }
}
#endif
