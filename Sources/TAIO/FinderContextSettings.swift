import SwiftUI

struct FinderContextSettings: View {
    @ObservedObject var controller: FinderContextController
    @ObservedObject var access: FinderFileAccess
    @EnvironmentObject private var permissions: PermissionCenter
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section(L10n.tr("finder.context.menu")) {
                    Toggle(L10n.tr("enable.context.menu"), isOn: $controller.enabled)
                    Toggle(L10n.tr("enable.on.external.and.mounted.network.drives"), isOn: $controller.includeExternal)
                    LabeledContent(L10n.tr("finder.extension"), value: controller.extensionEnabled ? L10n.tr("enabled") : L10n.tr("enable.taio.context.menu.in.system.settings"))
                    Button(L10n.tr("manage.finder.extensions")) { controller.openExtensionSettings() }
                    Text(L10n.tr("the.extension.adds.finder.actions.taio.checks.disk"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section(L10n.tr("fallback.for.icloud.drive.and.network.drives")) {
                    Toggle(L10n.tr("modifier.right.click.opens.taio.menu"), isOn: $controller.modifierMenu)
                    Picker(L10n.tr("modifier"), selection: $controller.cloudModifier) {
                        Text("Shift ⇧").tag("shift"); Text("Option ⌥").tag("option"); Text("Command ⌘").tag("command")
                    }
                    Toggle(L10n.tr("middle.click.opens.taio.menu"), isOn: $controller.middleClick)
                    Text(controller.monitorStatus).font(.caption)
                    Text(L10n.tr("if.the.extension.is.missing.use.modifier.right"))
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button(L10n.tr("check.finder.automation.access")) { controller.checkFinderAutomation() }
                        Button(L10n.tr("accessibility")) { permissions.openSettings(for: .accessibility) }
                        Button(L10n.tr("input.monitoring")) { permissions.openSettings(for: .inputMonitoring) }
                        Button(L10n.tr("automation.findercontextsettings")) { permissions.openSettings(for: .automation) }
                    }
                }
                Section(L10n.tr("disk.and.cloud.folder.access")) {
                    Text(L10n.tr("choose.the.folders.you.need.icloud.drive.has"))
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(access.grants) { grant in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(grant.path).lineLimit(2).textSelection(.enabled)
                                Spacer()
                                Button(L10n.tr("reauthorize")) { _ = access.authorize(suggested: URL(fileURLWithPath: grant.path)) }
                                Button(L10n.tr("remove")) { access.remove(grant) }
                            }
                            Text(access.status(grant)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Button(L10n.tr("choose.and.authorize.folder")) { _ = access.authorize() }
                    HStack {
                        Button(L10n.tr("files.and.folders.access")) { permissions.openSettings(for: .filesAndFolders) }
                        Button(L10n.tr("full.disk.access")) { permissions.openSettings(for: .fullDiskAccess) }
                    }
                    Text(L10n.tr("read.only.offline.and.unavailable.cloud.files.report"))
                        .font(.caption).foregroundStyle(.secondary)
                    if let message = access.message { Text(message).font(.caption) }
                }
                if !controller.operationStatus.isEmpty {
                    Section(L10n.tr("recent.actions")) {
                        Text(controller.operationStatus)
                        if controller.isWorking { HStack { ProgressView().controlSize(.small); Button(L10n.tr("cancel")) { controller.cancel() } } }
                    }
                }
            }.toolForm()
                .navigationTitle(L10n.tr("context.menu.settings"))
                .toolbar { Button(L10n.tr("done")) { dismiss() } }
        }.frame(width: 680, height: 570)
    }
}
