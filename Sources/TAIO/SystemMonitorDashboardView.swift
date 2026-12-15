import SwiftUI
import Charts

struct SystemMonitorView: View {
    @EnvironmentObject private var monitor: SystemMonitorService
    @EnvironmentObject private var permissions: PermissionCenter
    @ObservedObject private var actions = SystemActionsController.shared
    @ObservedObject private var clamshell = ClamshellSleepController.shared
    @StateObject private var remoteServer = RemoteMonitorServer()
    @State private var showRemoteMonitor = false

    private let columns = [GridItem(.adaptive(minimum: 310), spacing: 16)]

    var body: some View {
        VStack(spacing: 0) {
            PermissionInlineBanner(
                permission: .automation,
                title: "部分系统快捷动作需要自动化权限",
                detail: "首次执行锁屏、清倒废纸篓或外观切换时，macOS 会请求对应权限。"
            )

            PermissionInlineBanner(
                permission: .bluetooth,
                title: "蓝牙设备信息需要蓝牙权限",
                detail: "用于显示已配对蓝牙设备和连接状态。"
            )

            ScrollView {
                VStack(spacing: 16) {
                LazyVGrid(columns: columns, spacing: 16) {
                    MetricCard(title: "CPU", value: TAIOFormat.percent(monitor.snapshot.cpuUsage), symbol: "cpu") {
                        VStack(spacing: 10) {
                            MetricChart(samples: monitor.samples, keyPath: \.cpu, color: .red)
                            HStack {
                                MetricLegend(title: "用户", value: TAIOFormat.percent(monitor.snapshot.cpuUser), color: .blue)
                                MetricLegend(title: "系统", value: TAIOFormat.percent(monitor.snapshot.cpuSystem), color: .red)
                                MetricLegend(title: "空闲", value: TAIOFormat.percent(monitor.snapshot.cpuIdle), color: .secondary)
                            }
                            Text(monitor.processorName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    MetricCard(
                        title: "内存",
                        value: "\(TAIOFormat.bytes.string(fromByteCount: Int64(monitor.snapshot.memoryUsed))) / \(TAIOFormat.bytes.string(fromByteCount: Int64(monitor.snapshot.memoryTotal)))",
                        symbol: "memorychip"
                    ) {
                        VStack(spacing: 10) {
                            ProgressView(value: monitor.snapshot.memoryUsage).tint(.blue)
                            MetricGrid(items: [
                                ("App", Int64(monitor.snapshot.memoryApp)),
                                ("有线", Int64(monitor.snapshot.memoryWired)),
                                ("压缩", Int64(monitor.snapshot.memoryCompressed)),
                                ("可用", Int64(monitor.snapshot.memoryAvailable))
                            ])
                            Text("缓存 \(TAIOFormat.bytes.string(fromByteCount: Int64(monitor.snapshot.memoryCached))) 可由系统按需回收")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    MetricCard(
                        title: "磁盘",
                        value: "\(TAIOFormat.bytes.string(fromByteCount: monitor.snapshot.diskUsed)) / \(TAIOFormat.bytes.string(fromByteCount: monitor.snapshot.diskTotal))",
                        symbol: "internaldrive"
                    ) {
                        VStack(spacing: 12) {
                            ProgressView(value: monitor.snapshot.diskTotal > 0 ? Double(monitor.snapshot.diskUsed) / Double(monitor.snapshot.diskTotal) : 0)
                                .tint(.purple)
                            HStack {
                                MetricLegend(title: "读取", value: TAIOFormat.speed(monitor.snapshot.diskReadRate), color: .blue)
                                MetricLegend(title: "写入", value: TAIOFormat.speed(monitor.snapshot.diskWriteRate), color: .orange)
                            }
                        }
                    }

                    MetricCard(
                        title: "网络",
                        value: monitor.snapshot.localIPAddress,
                        symbol: "network"
                    ) {
                        VStack(spacing: 12) {
                            HStack {
                                MetricLegend(title: "下载", value: TAIOFormat.speed(monitor.snapshot.downloadRate), color: .blue)
                                MetricLegend(title: "上传", value: TAIOFormat.speed(monitor.snapshot.uploadRate), color: .red)
                            }
                            NetworkChart(samples: monitor.samples)
                        }
                    }

                    MetricCard(title: "系统", value: monitor.modelName, symbol: "desktopcomputer") {
                        VStack(spacing: 9) {
                            InfoRow(title: "处理器核心", value: "\(monitor.coreCount)")
                            InfoRow(title: "系统负载", value: monitor.snapshot.loadAverages.map { $0.formatted(.number.precision(.fractionLength(2))) }.joined(separator: "  "))
                            InfoRow(title: "开机时间", value: TAIOFormat.uptime(monitor.systemUptime))
                        }
                    }

                    if monitor.snapshot.battery.isPresent {
                        MetricCard(
                            title: "电池",
                            value: TAIOFormat.percent(monitor.snapshot.battery.level),
                            symbol: monitor.snapshot.battery.isCharging ? "battery.100percent.bolt" : "battery.75percent"
                        ) {
                            VStack(spacing: 12) {
                                ProgressView(value: monitor.snapshot.battery.level).tint(.green)
                                Text(monitor.snapshot.battery.isCharging ? "已连接电源" : "正在使用电池")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }

                    if let gpu = monitor.gpuName {
                        MetricCard(title: "GPU", value: gpu, symbol: "cpu.fill") {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("静态设备信息由 Metal 提供。动态利用率、渲染器占用和显存需要机型相关的 IOReport 数据。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(monitor.snapshot.sensorStatus)
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                                Spacer()
                            }
                        }
                    }

                    MetricCard(title: "蓝牙", value: "\(monitor.snapshot.bluetoothDevices.filter(\.isConnected).count) 已连接", symbol: "dot.radiowaves.left.and.right") {
                        VStack(alignment: .leading, spacing: 6) {
                            if monitor.snapshot.bluetoothDevices.isEmpty {
                                Text("没有读取到已配对设备。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(monitor.snapshot.bluetoothDevices.prefix(4)) { device in
                                    HStack {
                                        Image(systemName: device.isConnected ? "bluetooth" : "circle.dashed")
                                            .foregroundStyle(device.isConnected ? .blue : .secondary)
                                        Text(device.name).lineLimit(1)
                                        Spacer()
                                        Text(device.isConnected ? "已连接" : "未连接")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }

                    GroupBox("快捷操作") {
                    VStack(alignment: .leading, spacing: 10) {
                    Text("合盖不休眠：\(clamshell.status)").font(.callout).foregroundStyle(.secondary)
                    if let error = clamshell.errorMessage { Text(error).font(.caption).foregroundStyle(.red) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 10)], spacing: 10) {
                        QuickActionButton(title: clamshell.isEnabled ? "关闭合盖不休眠" : "合盖不休眠", symbol: "laptopcomputer", action: clamshell.toggle)
                            .disabled(clamshell.isBusy)
                        QuickActionButton(
                            title: actions.isKeepingAwake ? "停止保持唤醒" : "保持唤醒",
                            symbol: actions.isKeepingAwake ? "cup.and.saucer.fill" : "cup.and.saucer",
                            action: actions.toggleKeepAwake
                        )
                        QuickActionButton(title: "启动屏幕保护", symbol: "play.display", action: actions.startScreenSaver)
                        QuickActionButton(title: "关闭显示器", symbol: "display", action: actions.sleepDisplay)
                        QuickActionButton(title: "切换深色模式", symbol: "circle.lefthalf.filled", action: actions.toggleSystemAppearance)
                        QuickActionButton(title: "电池设置", symbol: "battery.50percent", action: actions.openBatterySettings)
                        QuickActionButton(title: "显示器设置", symbol: "display.2", action: actions.openDisplaySettings)
                        QuickActionButton(title: "锁定屏幕", symbol: "lock.display", action: actions.lockScreen)
                        QuickActionButton(title: "清倒废纸篓", symbol: "trash", action: actions.emptyTrash)
                        QuickActionButton(title: "清洁屏幕", symbol: "sparkles", action: actions.cleanScreen)
                        QuickActionButton(title: "清洁键盘", symbol: "keyboard", action: actions.cleanKeyboard)
                        QuickActionButton(title: "隐藏/显示桌面文件", symbol: "desktopcomputer", action: actions.toggleDesktopFiles)
                        QuickActionButton(title: "自动隐藏程序坞", symbol: "dock.rectangle", action: actions.toggleDockAutoHide)
                        QuickActionButton(title: "自动隐藏菜单栏", symbol: "menubar.rectangle", action: actions.toggleMenuBarAutoHide)
                        QuickActionButton(title: "活动监视器", symbol: "waveform.path.ecg", action: actions.openActivityMonitor)
                        QuickActionButton(title: "系统信息", symbol: "info.circle", action: actions.openSystemInformation)
                        QuickActionButton(title: "磁盘工具", symbol: "externaldrive", action: actions.openDiskUtility)
                        QuickActionButton(title: "登录项设置", symbol: "power", action: actions.openLoginItemsSettings)
                        QuickActionButton(title: "专注模式设置", symbol: "moon", action: actions.openFocusSettings)
                        QuickActionButton(title: "手机查看", symbol: "iphone.and.arrow.forward", action: { showRemoteMonitor = true })
                    }
                    .padding(8)
                    }
                }
            }
            .padding(20)
            }
        }
        .navigationTitle("系统监测")
        .toolbar {
            Button { monitor.sample() } label: { Label("刷新", systemImage: "arrow.clockwise") }
        }
        .alert("无法完成系统操作", isPresented: Binding(
            get: { actions.errorMessage != nil },
            set: { if !$0 { actions.errorMessage = nil } }
        )) {
            Button("好") { actions.errorMessage = nil }
        } message: {
            Text(actions.errorMessage ?? "未知错误")
        }
        .sheet(isPresented: $showRemoteMonitor) {
            RemoteMonitorAccessView(server: remoteServer, monitor: monitor)
        }
        .onAppear { monitor.setDetailsVisible(true) }
        .onDisappear {
            remoteServer.stop()
            monitor.setDetailsVisible(false)
        }
    }
}

private struct MetricCard<Content: View>: View {
    let title: String
    let value: String
    let symbol: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Label(title, systemImage: symbol).font(.headline)
                Spacer(minLength: 8)
                Text(value).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.75)
            }
            content.frame(minHeight: 82)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .toolSurface()
    }
}

private struct MetricChart: View {
    let samples: [SystemSample]
    let keyPath: KeyPath<SystemSample, Double>
    let color: Color

    var body: some View {
        Chart(samples) { sample in
            AreaMark(x: .value("时间", sample.date), y: .value("数值", sample[keyPath: keyPath]))
                .foregroundStyle(color.opacity(0.18))
            LineMark(x: .value("时间", sample.date), y: .value("数值", sample[keyPath: keyPath]))
                .foregroundStyle(color)
        }
        .chartYScale(domain: 0...1)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .frame(height: 62)
    }
}

private struct NetworkChart: View {
    let samples: [SystemSample]

    private var maximum: Double {
        max(1, samples.map { Double(max($0.download, $0.upload)) }.max() ?? 1)
    }

    var body: some View {
        Chart(samples) { sample in
            LineMark(x: .value("时间", sample.date), y: .value("下载", sample.download))
                .foregroundStyle(.blue)
            LineMark(x: .value("时间", sample.date), y: .value("上传", sample.upload))
                .foregroundStyle(.red)
        }
        .chartYScale(domain: 0...maximum)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .frame(height: 62)
    }
}

private struct MetricLegend: View {
    let title: String
    let value: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value).monospacedDigit()
        }
        .font(.caption)
        .frame(maxWidth: .infinity)
    }
}

private struct MetricGrid: View {
    let items: [(String, Int64)]

    var body: some View {
        Grid(horizontalSpacing: 16, verticalSpacing: 7) {
            ForEach(Array(stride(from: 0, to: items.count, by: 2)), id: \.self) { index in
                GridRow {
                    item(items[index])
                    if index + 1 < items.count { item(items[index + 1]) }
                }
            }
        }
    }

    private func item(_ item: (String, Int64)) -> some View {
        HStack {
            Text(item.0).foregroundStyle(.secondary)
            Spacer()
            Text(TAIOFormat.bytes.string(fromByteCount: item.1)).monospacedDigit()
        }
        .font(.caption)
    }
}

private struct InfoRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit().lineLimit(1)
        }
        .font(.caption)
    }
}

private struct QuickActionButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 5)
        }
        .buttonStyle(.bordered)
    }
}
