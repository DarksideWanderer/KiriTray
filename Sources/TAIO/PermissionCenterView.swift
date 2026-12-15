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
                        Text(permissions.guided.isEmpty ? "已启用的功能没有待授权项" : "已启用的功能有 \(permissions.missingCount) 项待授权")
                            .font(.headline)
                        Text("按需授权即可。录屏麦克风、蓝牙和登录启动均为可选项。")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if !permissions.guided.isEmpty {
                        Button("逐项检查") { showWizard = true }.buttonStyle(.borderedProminent)
                    }
                }.padding(.vertical, 4)
            }
            rows("已启用的功能", items: known.filter { enabled.contains($0.id) })
            rows("按需启用", items: known.filter { !enabled.contains($0.id) })
            if !manual.isEmpty {
                Section {
                    ForEach(manual) { PermissionLine(descriptor: $0) }
                } header: {
                    Text("手动核对")
                } footer: {
                    Text("TAIO 无法自动确认这些项目的状态。遇到相关操作失败时，可打开系统设置检查。")
                }
            }
        }
        .toolForm()
        .navigationTitle("权限管理")
        .toolbar { Button("重新检查", systemImage: "arrow.clockwise") { permissions.refresh() } }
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
                Button(status == .notDetermined ? "请求授权" : "打开设置") {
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
                Button("请求授权") {
                    requesting = true
                    Task { _ = await permissions.request(descriptor.id); requesting = false }
                }.disabled(requesting)
            } else {
                Button("打开设置") { permissions.openSettings(for: descriptor.id) }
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
                    Text("权限检查").font(.headline)
                    Text("仅检查已启用的功能，任何一项都可以跳过。")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭") { dismiss() }
            }
            .padding(16)

            Divider()

            Group {
                if completed {
                    completionView
                } else if let current {
                    stepView(current)
                } else {
                    ProgressView("正在检查权限…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            HStack {
                if !steps.isEmpty && !completed {
                    ProgressView(value: Double(min(index, steps.count)), total: Double(steps.count))
                        .frame(width: 180)
                    Text("第 \(min(index + 1, steps.count)) / \(steps.count) 项")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !completed {
                    Button("跳过这一项") { advance() }.disabled(isWorking)
                    Button("我已完成，继续") { checkAndAdvance() }.disabled(isWorking)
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
                        Label(descriptor.canRequestInApp ? "立即请求授权" : "打开对应系统设置", systemImage: descriptor.canRequestInApp ? "checkmark.shield" : "gear")
                            .frame(width: 220)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(isWorking)

                    Button("直接打开系统设置") {
                        permissions.openSettings(for: descriptor.id)
                        message = "完成设置后，点击“我已完成，继续”。"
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
            Text(permissions.missingCount == 0 ? "权限配置完成" : "完成本轮检查")
                .font(.title2.bold())
            Text(permissions.missingCount == 0 ? "已启用的功能没有待授权项。" : "还有 \(permissions.missingCount) 项未授权，可以随时重新运行向导。")
                .foregroundStyle(.secondary)
            Button("重新检查") {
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
                message = "尚未检测到授权。完成系统设置后，点击“我已完成，继续”。"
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
            message = "TAIO 已打开对应设置页面。完成后返回这里继续检查。"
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
