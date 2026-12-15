import SwiftUI

struct SettingsView: View {
    @ObservedObject private var clamshell = ClamshellSleepController.shared
    @EnvironmentObject private var clipboard: ClipboardStore
    @EnvironmentObject private var capture: CaptureCoordinator
    @EnvironmentObject private var permissions: PermissionCenter

    @AppStorage(L10n.preference) private var language = ""
    @State private var captureSettings = false

    var body: some View {
        TabView {
            Form {
                Picker(L10n.tr("interface.language"), selection: $language) {
                    Text(L10n.tr("follow.system")).tag("")
                    ForEach(L10n.languages, id: \.self) { code in
                        Text(verbatim: L10n.names[code] ?? code).tag(code)
                    }
                }
                Text(L10n.tr("restart.taio.to.apply.the.language.to.windows"))
                    .font(.callout).foregroundStyle(.secondary)
            }.toolForm().tabItem { Label(L10n.tr("general"), systemImage: "gearshape") }
            Form {
                Toggle(L10n.tr("power.closed.lid.short"), isOn: Binding(get: { clamshell.isEnabled }, set: { _ in clamshell.toggle() }))
                    .disabled(clamshell.isBusy)
                Text(clamshell.status).foregroundStyle(.secondary)
                Text(L10n.tr("works.on.ac.or.battery.and.stays.active"))
                Text(L10n.tr("blocks.sleep.including.manual.sleep.but.allows.shutdown"))
                    .font(.callout).foregroundStyle(.secondary)
                if let error = clamshell.errorMessage { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            }.toolForm().tabItem { Label(L10n.tr("power"), systemImage: "battery.75percent") }
            Form {
                LabeledContent(L10n.tr("screen.capture"), value: capture.shortcutDescription)
                Text(capture.shortcutStatus).foregroundStyle(.secondary)
                Button(L10n.tr("capture.settings.settingsview")) { captureSettings = true }
                    .sheet(isPresented: $captureSettings) { CaptureSettingsView(capture: capture, initialTab: .shortcuts) }
            }.toolForm().tabItem { Label(L10n.tr("shortcuts"), systemImage: "keyboard") }

            Form {
                Toggle(L10n.tr("record.clipboard.history"), isOn: $clipboard.isMonitoring)
                Stepper(L10n.tr("non.favorite.limit", "\(clipboard.historyLimit)"), value: $clipboard.historyLimit, in: 50...2_000, step: 50)
                Toggle(L10n.tr("ignore.duplicates"), isOn: $clipboard.ignoresDuplicates)
            }
            .toolForm()
            .tabItem { Label("iCopy", systemImage: "clipboard") }

            ModuleSettings()
                .tabItem { Label(L10n.tr("worker.modules"), systemImage: "square.grid.2x2") }

            PermissionCenterView()
                .tabItem { Label(L10n.tr("permissions.settingsview"), systemImage: "hand.raised") }
        }
        .frame(width: 650, height: 490)
    }
}
