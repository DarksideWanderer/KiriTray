import SwiftUI

extension Notification.Name { static let taioNavigate = Notification.Name("TAIO.navigate") }

struct ContentView: View {
    let services: TAIOAppServices
    @State private var permissionSection: AppSection?
    @State private var selection: AppSection? = .overview

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                sidebarItem(.overview)
                ForEach(ToolGroup.allCases) { group in
                    Section(group.title) {
                        ForEach(group.sections) { section in sidebarItem(section) }
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationTitle(AppIdentity.name)
            .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 280)
        } detail: {
            let section = selection ?? .overview
            destination(section)
                .id(section)
                .navigationTitle(section.title)
                .toolbar {
                    if !section.permissionGuide.isEmpty {
                        Button(L10n.tr("permissions"), systemImage: "hand.raised") { permissionSection = section }
                            .help(L10n.tr("permissions")).accessibilityIdentifier("permissions.guide")
                    }
                }
                .sheet(item: $permissionSection) { tool in
                    PermissionGuide(title: tool.title, ids: tool.permissionGuide).environmentObject(services.permissions)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
        }
        .onReceive(NotificationCenter.default.publisher(for: .taioNavigate)) { event in
            if let section = event.object as? AppSection { selection = section }
        }
    }

    private func sidebarItem(_ section: AppSection) -> some View {
        Label(section.title, systemImage: section.symbol)
            .accessibilityIdentifier("sidebar." + section.rawValue).tag(section)
    }

    @ViewBuilder private func destination(_ section: AppSection) -> some View {
        switch section {
        case .overview: OverviewView(selection: $selection)
        case .system:
            SystemMonitorView().environmentObject(services.systemMonitor).environmentObject(services.permissions)
        case .sound: SoundView()
        case .junk: JunkView()
        case .disk: DiskSpaceView().environmentObject(services.diskScanner)
        case .applications: ApplicationsView().environmentObject(services.applications).environmentObject(services.permissions)
        case .clipboard: ClipboardView().environmentObject(services.clipboard).environmentObject(services.permissions)
        case .archives: ArchiveView().environmentObject(services.archives)
        case .screenshot:
            ScreenshotView().environmentObject(services.capture)
                .environmentObject(services.capture.screenshots).environmentObject(services.permissions)
        case .finder:
            FinderToolsView().environmentObject(services.finderContext).environmentObject(services.finderContext.tools)
                .environmentObject(services.archives).environmentObject(services.diskScanner)
                .environmentObject(services.permissions)
        case .shortcuts: ShortcutExplorerView().environmentObject(services.flyKey).environmentObject(services.permissions)
        case .windows: WindowBrowserView().environmentObject(services.windowManager).environmentObject(services.permissions)
        case .iTab: ITabSettingsView().environmentObject(services.iTab).environmentObject(services.permissions)
        case .menuBar: MenuBarManagerView().environmentObject(services.menuBarManager).environmentObject(services.permissions)
        case .automation: AppOffView().environmentObject(services.appOff).environmentObject(services.permissions)
        case .permissions: PermissionCenterView().environmentObject(services.permissions)
        }
    }
}

extension AppSection {
    // Contextual help is separate from the setup checklist. Viewing a page
    // neither requests these permissions nor makes them prerequisites.
    var permissionGuide: [PermissionID] {
        switch self {
        case .overview, .permissions: []
        case .applications: [.appManagement, .filesAndFolders, .automation]
        case .finder: [.finderExtension, .filesAndFolders, .automation, .accessibility, .inputMonitoring]
        case .screenshot: [.screenRecording, .microphone, .accessibility, .filesAndFolders]
        case .disk, .junk: [.filesAndFolders, .fullDiskAccess]
        case .archives: [.filesAndFolders]
        case .clipboard: [.accessibility, .filesAndFolders]
        case .shortcuts: [.accessibility, .inputMonitoring]
        case .windows: [.accessibility, .screenRecording]
        case .iTab: [.accessibility, .screenRecording, .inputMonitoring]
        case .menuBar: [.accessibility, .screenRecording, .loginItems]
        case .sound: [.systemAudio]
        case .system: [.bluetooth, .automation, .localNetwork, .accessibility]
        case .automation: [.screenRecording, .loginItems]
        }
    }
}
