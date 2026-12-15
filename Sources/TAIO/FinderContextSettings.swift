import SwiftUI

struct FinderContextSettings: View {
    @ObservedObject var controller: FinderContextController
    @ObservedObject var access: FinderFileAccess
    @EnvironmentObject private var permissions: PermissionCenter
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section("Finder 右键菜单") {
                    Toggle("启用超级右键", isOn: $controller.enabled)
                    Toggle("在外接磁盘和已挂载的网络盘启用菜单", isOn: $controller.includeExternal)
                    LabeledContent("Finder 扩展", value: controller.extensionEnabled ? "已启用" : "请在系统设置中启用 TAIO 超级右键")
                    Button("管理 Finder 扩展…") { controller.openExtensionSettings() }
                    Text("扩展负责在 Finder 原菜单中添加功能；磁盘访问由实际执行操作的 TAIO 单独校验。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("iCloud Drive 与网络盘备用入口") {
                    Toggle("按修饰键＋右键显示 TAIO 菜单", isOn: $controller.modifierMenu)
                    Picker("修饰键", selection: $controller.cloudModifier) {
                        Text("Shift ⇧").tag("shift"); Text("Option ⌥").tag("option"); Text("Command ⌘").tag("command")
                    }
                    Toggle("鼠标中键显示 TAIO 菜单", isOn: $controller.middleClick)
                    Text(controller.monitorStatus).font(.caption)
                    Text("Finder 没有显示扩展菜单时，可用修饰键加右键打开 TAIO 菜单。备用入口读取前台 Finder 窗口的选区，操作空白处前请先取消选择。")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("检查 Finder 自动化权限") { controller.checkFinderAutomation() }
                        Button("辅助功能") { permissions.openSettings(for: .accessibility) }
                        Button("输入监控") { permissions.openSettings(for: .inputMonitoring) }
                        Button("自动化") { permissions.openSettings(for: .automation) }
                    }
                }
                Section("磁盘与云盘目录授权") {
                    Text("选择实际需要操作的目录。iCloud Drive 没有统一的“全部授权”开关；目录访问、云端下载和完整磁盘访问是不同状态。")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(access.grants) { grant in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(grant.path).lineLimit(2).textSelection(.enabled)
                                Spacer()
                                Button("重新授权") { _ = access.authorize(suggested: URL(fileURLWithPath: grant.path)) }
                                Button("移除") { access.remove(grant) }
                            }
                            Text(access.status(grant)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Button("选择并授权目录…") { _ = access.authorize() }
                    HStack {
                        Button("文件与文件夹权限…") { permissions.openSettings(for: .filesAndFolders) }
                        Button("完整磁盘访问…") { permissions.openSettings(for: .fullDiskAccess) }
                    }
                    Text("只读磁盘、未挂载磁盘或云端文件不可用时会报告具体错误。同名目标不会被静默覆盖。完整磁盘访问需在系统设置确认，TAIO 不假定已获得。")
                        .font(.caption).foregroundStyle(.secondary)
                    if let message = access.message { Text(message).font(.caption) }
                }
                if !controller.operationStatus.isEmpty {
                    Section("最近操作") {
                        Text(controller.operationStatus)
                        if controller.isWorking { HStack { ProgressView().controlSize(.small); Button("取消") { controller.cancel() } } }
                    }
                }
            }.toolForm()
                .navigationTitle("超级右键设置")
                .toolbar { Button("完成") { dismiss() } }
        }.frame(width: 680, height: 570)
    }
}
