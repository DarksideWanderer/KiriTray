import SwiftUI

struct PermissionCenterView: View {
    @EnvironmentObject private var permissions: PermissionCenter
    @State private var showWizard = false

    var body: some View {
        let enabled = PermissionCenter.guidedIDs()
        let known = permissions.descriptors.filter { permissions.status(for: $0.id) != .unknown }
        let manual = permissions.descriptors.filter { permissions.status(for: $0.id) == .unknown }
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "hand.raised").font(.title2).foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(permissions.guided.isEmpty ? L10n.tr("all.enabled.features.have.access") : L10n.tr("pending.permissions", "\(permissions.missingCount)"))
                            .font(.headline)
                        Text(L10n.tr("grant.only.what.you.need.microphone.bluetooth.and"))
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if !permissions.guided.isEmpty {
                        Button(L10n.tr("check.one.by.one")) { showWizard = true }.buttonStyle(.borderedProminent)
                    }
                }.padding(.vertical, 4)
            }
            rows(L10n.tr("enabled.features"), items: known.filter { enabled.contains($0.id) })
            rows(L10n.tr("optional.features"), items: known.filter { !enabled.contains($0.id) })
            if !manual.isEmpty {
                Section {
                    ForEach(manual) { PermissionLine(descriptor: $0) }
                } header: {
                    Text(L10n.tr("check.manually"))
                } footer: {
                    Text(L10n.tr("taio.cannot.check.these.automatically.check.system.settings"))
                }
            }
        }
        .toolForm()
        .navigationTitle(L10n.tr("permissions"))
        .toolbar { Button(L10n.tr("check.again"), systemImage: "arrow.clockwise") { permissions.refresh() } }
        .sheet(isPresented: $showWizard) { PermissionWizardView().environmentObject(permissions) }
        .onAppear { permissions.refresh() }
    }

    @ViewBuilder private func rows(_ title: String, items: [PermissionDescriptor]) -> some View {
        if !items.isEmpty {
            Section(title) { ForEach(items) { PermissionLine(descriptor: $0) } }
        }
    }
}

struct PermissionInlineBanner: View {
    @EnvironmentObject private var permissions: PermissionCenter
    let permission: PermissionID
    let title: String
    let detail: String
    var inset = true

    private var status: PermissionStatus { permissions.status(for: permission) }

    var body: some View {
        if status.requiresAction {
            HStack(spacing: 12) {
                Image(systemName: "hand.raised.fill")
                    .foregroundStyle(.orange)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.callout.weight(.semibold))
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(status == .notDetermined ? L10n.tr("request.access") : L10n.tr("open.settings")) {
                    if status == .notDetermined {
                        Task { _ = await permissions.request(permission) }
                    } else {
                        permissions.openSettings(for: permission)
                    }
                }
            }
            .padding(12)
            .background(.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: ToolStyle.radius))
            .overlay {
                RoundedRectangle(cornerRadius: ToolStyle.radius)
                    .stroke(Color.orange.opacity(0.22))
            }
            .padding(.horizontal, inset ? ToolStyle.inset : 0)
            .padding(.top, inset ? 10 : 0)
        }
    }
}

private struct PermissionLine: View {
    @EnvironmentObject private var permissions: PermissionCenter
    let descriptor: PermissionDescriptor
    @State private var requesting = false

    var body: some View {
        let status = permissions.status(for: descriptor.id)
        HStack(spacing: 12) {
            Image(systemName: descriptor.symbol).font(.title3).foregroundStyle(.tint).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(descriptor.title).fontWeight(.medium)
                Text(descriptor.shortDescription).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if status != .unknown { PermissionStatusBadge(status: status) }
            if status == .notDetermined, descriptor.canRequestInApp, descriptor.id != .loginItems {
                Button(L10n.tr("request.access")) {
                    requesting = true
                    Task { _ = await permissions.request(descriptor.id); requesting = false }
                }.disabled(requesting)
            } else {
                Button(L10n.tr("open.settings")) { permissions.openSettings(for: descriptor.id) }
            }
        }
        .padding(.vertical, 3)
        .help(descriptor.purpose + "\n" + descriptor.usedBy)
    }
}

private struct PermissionStatusBadge: View {
    let status: PermissionStatus

    var body: some View {
        Label(status.title, systemImage: status.symbol)
            .font(.caption.weight(.medium))
            .foregroundStyle(status.tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(status.tint.opacity(0.11), in: Capsule())
    }
}

struct PermissionWizardView: View {
    @EnvironmentObject private var permissions: PermissionCenter
    @Environment(\.dismiss) private var dismiss
    @State private var steps: [PermissionDescriptor] = []
    @State private var index = 0
    @State private var isWorking = false
    @State private var message = ""

    private var current: PermissionDescriptor? {
        steps.indices.contains(index) ? steps[index] : nil
    }

    private var completed: Bool {
        index >= steps.count
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.tr("permission.check")).font(.headline)
                    Text(L10n.tr("only.enabled.features.are.checked.skip.any.step"))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L10n.tr("close")) { dismiss() }
            }
            .padding(16)

            Divider()

            Group {
                if completed {
                    completionView
                } else if let current {
                    stepView(current)
                } else {
                    ProgressView(L10n.tr("checking.permissions"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            HStack {
                if !steps.isEmpty && !completed {
                    ProgressView(value: Double(min(index, steps.count)), total: Double(steps.count))
                        .frame(width: 180)
                    Text(L10n.tr("permissions.progress", "\(min(index + 1, steps.count))", "\(steps.count)"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !completed {
                    Button(L10n.tr("skip")) { advance() }.disabled(isWorking)
                    Button(L10n.tr("done.continue")) { checkAndAdvance() }.disabled(isWorking)
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(18)
        }
        .frame(minWidth: 540, idealWidth: 620, minHeight: 500, idealHeight: 600)
        .onAppear(perform: prepare)
    }

    private func stepView(_ descriptor: PermissionDescriptor) -> some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: descriptor.symbol)
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(.blue)
                    .frame(width: 64, height: 64)
                    .background(.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 18))

                VStack(spacing: 8) {
                    Text(descriptor.title).font(.title2.bold())
                    Text(descriptor.shortDescription).font(.title3).foregroundStyle(.secondary)
                }

                Text(descriptor.purpose)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 470)

                Label(descriptor.usedBy, systemImage: "app.badge")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.quaternary.opacity(0.45), in: Capsule())

                VStack(spacing: 10) {
                    Button {
                        requestCurrent()
                    } label: {
                        Label(descriptor.canRequestInApp ? L10n.tr("request.now") : L10n.tr("open.relevant.settings"), systemImage: descriptor.canRequestInApp ? "checkmark.shield" : "gear")
                            .frame(width: 220)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(isWorking)

                    Button(L10n.tr("go.to.system.settings")) {
                        permissions.openSettings(for: descriptor.id)
                        message = L10n.tr("after.setup.click.done.continue")
                    }
                }

                if !message.isEmpty {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(28)
        }
        .scrollIndicators(.automatic)
    }

    private var completionView: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: permissions.missingCount == 0 ? "checkmark.seal.fill" : "exclamationmark.shield.fill")
                .font(.system(size: 70))
                .foregroundStyle(permissions.missingCount == 0 ? .green : .orange)
            Text(permissions.missingCount == 0 ? L10n.tr("permissions.configured") : L10n.tr("finish.check"))
                .font(.title2.bold())
            Text(permissions.missingCount == 0 ? L10n.tr("no.pending.permissions.for.active.features") : L10n.tr("pending.run.this.check.again.anytime", "\(permissions.missingCount)"))
                .foregroundStyle(.secondary)
            Button(L10n.tr("check.again")) {
                permissions.refresh()
                prepare()
            }
            .buttonStyle(.borderedProminent)
            Spacer()
        }
    }

    private func prepare() {
        permissions.refresh()
        steps = permissions.guided
        index = 0
        message = ""
    }

    private func requestCurrent() {
        guard let current else { return }
        isWorking = true
        message = ""
        Task {
            _ = await permissions.request(current.id)
            permissions.refresh()
            isWorking = false
            if permissions.status(for: current.id).isGranted {
                if self.current?.id == current.id { advance() }
            } else {
                message = L10n.tr("access.not.detected.finish.setup.and.click.done")
            }
        }
    }

    private func checkAndAdvance() {
        guard let current else { return }
        permissions.refresh()
        if permissions.status(for: current.id).isGranted {
            advance()
        } else {
            permissions.openSettings(for: current.id)
            message = L10n.tr("settings.opened.return.here.when.done")
        }
    }

    private func advance() {
        message = ""
        withAnimation(.snappy) { index += 1 }
    }
}

extension PermissionStatus {
    var symbol: String {
        switch self {
        case .granted: "checkmark.circle.fill"
        case .denied: "xmark.circle.fill"
        case .notDetermined: "questionmark.circle"
        case .requiresApproval: "exclamationmark.circle.fill"
        case .unavailable: "minus.circle"
        case .unknown: "magnifyingglass.circle"
        }
    }

    var tint: Color {
        switch self {
        case .granted: .green
        case .denied: .red
        case .notDetermined: .blue
        case .requiresApproval: .orange
        case .unavailable: .secondary
        case .unknown: .secondary
        }
    }
}
