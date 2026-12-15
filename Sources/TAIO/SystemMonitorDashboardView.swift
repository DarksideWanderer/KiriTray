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
                title: L10n.tr("some.system.actions.need.automation.access"),
                detail: L10n.tr("macos.prompts.on.first.use.of.screen.lock")
            )

            ScrollView {
                VStack(spacing: 16) {
                LazyVGrid(columns: columns, spacing: 16) {
                    MetricCard(title: "CPU", value: TAIOFormat.percent(monitor.snapshot.cpuUsage), symbol: "cpu") {
                        VStack(spacing: 10) {
                            MetricChart(samples: monitor.samples, value: { $0.cpu }, color: .red).frame(height: 62)
                            HStack {
                                MetricLegend(title: L10n.tr("user"), value: TAIOFormat.percent(monitor.snapshot.cpuUser), color: .blue)
                                MetricLegend(title: L10n.tr("system"), value: TAIOFormat.percent(monitor.snapshot.cpuSystem), color: .red)
                                MetricLegend(title: L10n.tr("idle.systemmonitordashboardview"), value: TAIOFormat.percent(monitor.snapshot.cpuIdle), color: .secondary)
                            }
                            HStack {
                                Text(monitor.processorName).foregroundStyle(.secondary)
                                Spacer()
                                SensorValue(temperature: monitor.snapshot.temperatures.cpu)
                            }.font(.callout)
                        }
                    }

                    if let gpu = monitor.gpuName {
                        MetricCard(title: "GPU", value: monitor.snapshot.gpuUsage.map(TAIOFormat.percent) ?? "—", symbol: "cpu.fill") {
                            VStack(spacing: 12) {
                                Group {
                                    if monitor.snapshot.gpuUsage != nil {
                                        MetricChart(samples: monitor.samples, value: { $0.gpu }, color: .purple)
                                    } else {
                                        Text(L10n.tr("monitor.gpu.unavailable")).font(.caption).foregroundStyle(.secondary)
                                    }
                                }.frame(height: 83)
                                HStack {
                                    Text(gpu).foregroundStyle(.secondary)
                                    Spacer()
                                    SensorValue(temperature: monitor.snapshot.temperatures.gpu)
                                }.font(.callout)
                            }
                        }
                    }

                    MetricCard(
                        title: L10n.tr("memory"),
                        value: "\(TAIOFormat.bytes(Int64(monitor.snapshot.memoryUsed))) / \(TAIOFormat.bytes(Int64(monitor.snapshot.memoryTotal)))",
                        symbol: "memorychip"
                    ) {
                        VStack(spacing: 10) {
                            ProgressView(value: monitor.snapshot.memoryUsage).tint(.blue)
                            MetricGrid(items: [
                                ("App", Int64(monitor.snapshot.memoryApp)),
                                (L10n.tr("wired"), Int64(monitor.snapshot.memoryWired)),
                                (L10n.tr("compress"), Int64(monitor.snapshot.memoryCompressed)),
                                (L10n.tr("available"), Int64(monitor.snapshot.memoryAvailable))
                            ])
                            Text(L10n.tr("system.can.reclaim.of.cache.as.needed", TAIOFormat.bytes(Int64(monitor.snapshot.memoryCached))))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    if monitor.snapshot.battery.isPresent {
                        MetricCard(
                            title: L10n.tr("battery"),
                            value: TAIOFormat.percent(monitor.snapshot.battery.level),
                            symbol: monitor.snapshot.battery.isCharging ? "battery.100percent.bolt" : "battery.75percent"
                        ) {
                            VStack(spacing: 12) {
                                ProgressView(value: monitor.snapshot.battery.level).tint(.green)
                                HStack {
                                    Text(monitor.snapshot.battery.isCharging ? L10n.tr("power.connected") : L10n.tr("running.on.battery"))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    SensorValue(temperature: monitor.snapshot.temperatures.battery)
                                }.font(.callout)
                            }
                        }
                    }

                    MetricCard(
                        title: L10n.tr("disk"),
                        value: "\(TAIOFormat.bytes(monitor.snapshot.diskUsed)) / \(TAIOFormat.bytes(monitor.snapshot.diskTotal))",
                        symbol: "internaldrive"
                    ) {
                        VStack(spacing: 12) {
                            ProgressView(value: monitor.snapshot.diskTotal > 0 ? Double(monitor.snapshot.diskUsed) / Double(monitor.snapshot.diskTotal) : 0)
                                .tint(.purple)
                            HStack {
                                MetricLegend(title: L10n.tr("read.systemmonitordashboardview"), value: TAIOFormat.speed(monitor.snapshot.diskReadRate), color: .blue)
                                MetricLegend(title: L10n.tr("write.systemmonitordashboardview"), value: TAIOFormat.speed(monitor.snapshot.diskWriteRate), color: .orange)
                            }
                        }
                    }

                    MetricCard(
                        title: L10n.tr("network"),
                        value: monitor.snapshot.localIPAddress,
                        symbol: "network"
                    ) {
                        VStack(spacing: 12) {
                            HStack {
                                MetricLegend(title: L10n.tr("download"), value: TAIOFormat.speed(monitor.snapshot.downloadRate), color: .blue)
                                MetricLegend(title: L10n.tr("upload"), value: TAIOFormat.speed(monitor.snapshot.uploadRate), color: .red)
                            }
                            NetworkChart(samples: monitor.samples)
                        }
                    }

                    MetricCard(title: L10n.tr("system"), value: monitor.modelName, symbol: "desktopcomputer") {
                        VStack(spacing: 9) {
                            InfoRow(title: L10n.tr("cpu.cores"), value: "\(monitor.coreCount)")
                            InfoRow(title: L10n.tr("load.average"), value: monitor.snapshot.loadAverages.map { $0.formatted(.number.precision(.fractionLength(2)).locale(L10n.current.locale)) }.joined(separator: "  "))
                            InfoRow(title: L10n.tr("uptime"), value: TAIOFormat.uptime(monitor.systemUptime))
                        }
                    }

                    MetricCard(title: L10n.tr("bluetooth"), value: L10n.tr("connected", "\(monitor.snapshot.bluetoothDevices.filter(\.isConnected).count)"), symbol: "dot.radiowaves.left.and.right") {
                        VStack(alignment: .leading, spacing: 6) {
                            if permissions.status(for: .bluetooth).requiresAction {
                                PermissionInlineBanner(
                                    permission: .bluetooth,
                                    title: L10n.tr("device.details.require.bluetooth.access"),
                                    detail: L10n.tr("show.paired.bluetooth.devices.and.connections"),
                                    inset: false
                                )
                            } else if monitor.snapshot.bluetoothDevices.isEmpty {
                                Text(L10n.tr("no.paired.devices.reported"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(monitor.snapshot.bluetoothDevices.prefix(4)) { device in
                                    HStack {
                                        Image(systemName: device.isConnected ? "bluetooth" : "circle.dashed")
                                            .foregroundStyle(device.isConnected ? .blue : .secondary)
                                        Text(device.name).lineLimit(1)
                                        Spacer()
                                        Text(device.isConnected ? L10n.tr("connected.systemmonitordashboardview") : L10n.tr("disconnected.systemmonitordashboardview"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }

                    GroupBox(L10n.tr("quick.actions")) {
                    VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.tr("closed.lid.mode", "\(clamshell.status)")).font(.callout).foregroundStyle(.secondary)
                    if let error = clamshell.errorMessage { Text(error).font(.caption).foregroundStyle(.red) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 10)], spacing: 10) {
                        QuickActionButton(title: clamshell.isEnabled ? L10n.tr("disable.closed.lid.mode") : L10n.tr("power.closed.lid.short"), symbol: "laptopcomputer", action: clamshell.toggle)
                            .disabled(clamshell.isBusy)
                        QuickActionButton(
                            title: actions.isKeepingAwake ? L10n.tr("stop.keeping.awake") : L10n.tr("keep.awake"),
                            symbol: actions.isKeepingAwake ? "cup.and.saucer.fill" : "cup.and.saucer",
                            action: actions.toggleKeepAwake
                        )
                        QuickActionButton(title: L10n.tr("start.screen.saver"), symbol: "play.display", action: actions.startScreenSaver)
                        QuickActionButton(title: L10n.tr("turn.display.off"), symbol: "display", action: actions.sleepDisplay)
                        QuickActionButton(title: L10n.tr("toggle.dark.mode"), symbol: "circle.lefthalf.filled", action: actions.toggleSystemAppearance)
                        QuickActionButton(title: L10n.tr("battery.settings"), symbol: "battery.50percent", action: actions.openBatterySettings)
                        QuickActionButton(title: L10n.tr("displays"), symbol: "display.2", action: actions.openDisplaySettings)
                        QuickActionButton(title: L10n.tr("lock.screen"), symbol: "lock.display", action: actions.lockScreen)
                        QuickActionButton(title: L10n.tr("empty.trash.systemmonitordashboardview"), symbol: "trash", action: actions.emptyTrash)
                        QuickActionButton(title: L10n.tr("clean.screen"), symbol: "sparkles", action: actions.cleanScreen)
                        QuickActionButton(title: L10n.tr("clean.keyboard"), symbol: "keyboard", action: actions.cleanKeyboard)
                        QuickActionButton(title: L10n.tr("toggle.desktop.files.systemmonitordashboardview"), symbol: "desktopcomputer", action: actions.toggleDesktopFiles)
                        QuickActionButton(title: L10n.tr("auto.hide.dock.systemmonitordashboardview"), symbol: "dock.rectangle", action: actions.toggleDockAutoHide)
                        QuickActionButton(title: L10n.tr("auto.hide.menu.bar.systemmonitordashboardview"), symbol: "menubar.rectangle", action: actions.toggleMenuBarAutoHide)
                        QuickActionButton(title: L10n.tr("activity.monitor"), symbol: "waveform.path.ecg", action: actions.openActivityMonitor)
                        QuickActionButton(title: L10n.tr("system.information"), symbol: "info.circle", action: actions.openSystemInformation)
                        QuickActionButton(title: L10n.tr("disk.utility"), symbol: "externaldrive", action: actions.openDiskUtility)
                        QuickActionButton(title: L10n.tr("login.settings"), symbol: "power", action: actions.openLoginItemsSettings)
                        QuickActionButton(title: L10n.tr("focus.settings"), symbol: "moon", action: actions.openFocusSettings)
                        QuickActionButton(title: L10n.tr("view.on.phone.systemmonitordashboardview"), symbol: "iphone.and.arrow.forward", action: { showRemoteMonitor = true })
                    }
                    .padding(8)
                    }
                }
            }
            .padding(20)
            }
        }
        .navigationTitle(L10n.tr("system.monitor"))
        .toolbar {
            Button { monitor.sample() } label: { Label(L10n.tr("refresh"), systemImage: "arrow.clockwise") }
        }
        .alert(L10n.tr("system.action.unavailable"), isPresented: Binding(
            get: { actions.errorMessage != nil },
            set: { if !$0 { actions.errorMessage = nil } }
        )) {
            if let issue = actions.permissionIssue {
                Button(PermissionCenter.descriptor(for: issue).title) { permissions.openSettings(for: issue) }
            }
            Button(L10n.tr("ok"), role: .cancel) { actions.errorMessage = nil }
        } message: {
            Text(actions.errorMessage ?? L10n.tr("unknown.error"))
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

private struct SensorValue: View {
    let temperature: Double?

    var body: some View {
        Label(TAIOFormat.temperature(temperature), systemImage: "thermometer.medium")
            .fontWeight(.medium).monospacedDigit()
            .help(temperature == nil ? L10n.tr("monitor.sensor.unavailable") : L10n.tr("monitor.temperature.peak"))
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
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .toolSurface()
    }
}

private struct MetricChart: View {
    let samples: [SystemSample]
    let value: (SystemSample) -> Double?
    let color: Color

    var body: some View {
        Chart(samples) { sample in
            if let reading = value(sample) {
                AreaMark(x: .value(L10n.tr("time"), sample.date), y: .value(L10n.tr("value"), reading))
                    .foregroundStyle(color.opacity(0.18))
                LineMark(x: .value(L10n.tr("time"), sample.date), y: .value(L10n.tr("value"), reading))
                    .foregroundStyle(color)
            }
        }
        .chartYScale(domain: 0...1)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
    }
}

private struct NetworkChart: View {
    let samples: [SystemSample]

    private var maximum: Double {
        max(1, samples.map { Double(max($0.download, $0.upload)) }.max() ?? 1)
    }

    var body: some View {
        Chart(samples) { sample in
            LineMark(x: .value(L10n.tr("time"), sample.date), y: .value(L10n.tr("download"), sample.download))
                .foregroundStyle(.blue)
            LineMark(x: .value(L10n.tr("time"), sample.date), y: .value(L10n.tr("upload"), sample.upload))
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
            Text(TAIOFormat.bytes(item.1)).monospacedDigit()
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
