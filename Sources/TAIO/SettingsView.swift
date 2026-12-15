import SwiftUI

struct SettingsView: View {
    @ObservedObject private var clamshell = ClamshellSleepController.shared
    @EnvironmentObject private var clipboard: ClipboardStore
    @EnvironmentObject private var capture: CaptureCoordinator
    @EnvironmentObject private var permissions: PermissionCenter

    @State private var captureSettings = false

    var body: some View {
        TabView {
            Form {
                Toggle("合盖不休眠", isOn: Binding(get: { clamshell.isEnabled }, set: { _ in clamshell.toggle() }))
                    .disabled(clamshell.isBusy)
                Text(clamshell.status).foregroundStyle(.secondary)
                Text("接电和电池供电均可手动开启。关闭主窗口后继续生效；关闭开关或退出 TAIO 后恢复休眠。需要管理员授权。")
                Text("此模式暂时禁止系统休眠（包括手动休眠），不影响关机。电池消耗会增加，合盖运行请保持通风。")
                    .font(.callout).foregroundStyle(.secondary)
                if let error = clamshell.errorMessage { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            }.toolForm().tabItem { Label("电源", systemImage: "battery.75percent") }
            Form {
                LabeledContent("截图与录屏", value: capture.shortcutDescription)
                Text(capture.shortcutStatus).foregroundStyle(.secondary)
                Button("截图与录屏设置…") { captureSettings = true }
                    .sheet(isPresented: $captureSettings) { CaptureSettingsView(capture: capture, initialTab: .shortcuts) }
            }.toolForm().tabItem { Label("快捷键", systemImage: "keyboard") }

            Form {
                Toggle("记录剪贴板历史", isOn: $clipboard.isMonitoring)
                Stepper("未收藏历史最多 \(clipboard.historyLimit) 条", value: $clipboard.historyLimit, in: 50...2_000, step: 50)
                Toggle("忽略重复内容", isOn: $clipboard.ignoresDuplicates)
            }
            .toolForm()
            .tabItem { Label("iCopy", systemImage: "clipboard") }

            PermissionCenterView()
                .tabItem { Label("权限", systemImage: "hand.raised") }
        }
        .frame(width: 650, height: 490)
    }
}
