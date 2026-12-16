import SwiftUI

#if !TAIO_CAPTURE_ISOLATION
@main
enum TAIOEntry {
    @MainActor static func main() {
        if Bundle.main.bundleURL.pathExtension == "xpc" { WorkerService.main() }
        TAIOApp.main()
    }
}

struct TAIOApp: App {
    @NSApplicationDelegateAdaptor(TAIOAppDelegate.self) private var appDelegate
    private var services: TAIOAppServices { .shared }

    var body: some Scene {
        // Finder URL callbacks must reuse the main window rather than create a group member.
        Window(AppIdentity.name, id: "main") {
            ContentView(services: services)
                .environment(\.locale, L10n.current.locale)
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
            CommandMenu(AppIdentity.name) {
                Button(L10n.tr("refresh.system.data")) { services.systemMonitor.sample() }
                    .keyboardShortcut("r")
            }
        }

        MenuBarExtra {
            MenuBarDashboard { services.menuBarManager.showAggregationPanel() }
                .environment(\.locale, L10n.current.locale)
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
                .environment(\.locale, L10n.current.locale)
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
        content.alert(L10n.tr("context.menu"), isPresented: Binding(
            get: { controller.errorMessage != nil }, set: { if !$0 { controller.errorMessage = nil } }
        )) {
            Button(L10n.tr("close")) { controller.errorMessage = nil }
            Button(L10n.tr("open.finder.tools")) { controller.onSettings?() }
        } message: { Text(controller.errorMessage ?? "") }
    }
}
#endif
