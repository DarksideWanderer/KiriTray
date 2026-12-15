import SwiftUI

struct MenuBarDashboard: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var clipboard: ClipboardStore
    @EnvironmentObject private var capture: CaptureCoordinator
    @EnvironmentObject private var preferences: MenuBarPreferences
    let showIcons: () -> Void

    var body: some View {
        DashboardPanel(
            displayMode: $preferences.displayMode, recording: capture.recording,
            startedAt: capture.startedAt, busy: capture.busy,
            recent: Array(clipboard.items.prefix(3)), monitoring: $clipboard.isMonitoring,
            open: { section in
                TAIOWindowLifecycle.shared.installPresenter { openWindow(id: "main") }
                TAIOWindowLifecycle.shared.showMainWindow(section: section)
            },
            screenshot: { capture.begin(record: false) }, record: { capture.toggleRecording() },
            showIcons: showIcons, copy: { clipboard.restore($0) }
        ) { LiveDashboardMetrics() }
    }
}

// Keep the two-second sampling subscription local to the meters.
private struct LiveDashboardMetrics: View {
    @EnvironmentObject private var monitor: SystemMonitorService

    var body: some View {
        DashboardMetrics(snapshot: monitor.snapshot, uptime: monitor.systemUptime)
            .onAppear { monitor.setDashboardVisible(true) }
            .onDisappear { monitor.setDashboardVisible(false) }
    }
}

struct MenuBarLabel: View {
    @ObservedObject var preferences: MenuBarPreferences
    @ObservedObject var monitor: SystemMonitorService

    var body: some View {
        switch preferences.displayMode {
        case .iconOnly:
            Label("TAIO", systemImage: "gauge.with.dots.needle.50percent")
        case .cpu:
            Label("C \(TAIOFormat.percent(monitor.snapshot.cpuUsage))", systemImage: "cpu")
        case .memory:
            Label("M \(TAIOFormat.percent(monitor.snapshot.memoryUsage))", systemImage: "memorychip")
        case .network:
            Label("↓ \(TAIOFormat.speed(monitor.snapshot.downloadRate))", systemImage: "network")
        case .disk:
            Label("D \(TAIOFormat.percent(monitor.snapshot.diskTotal > 0 ? Double(monitor.snapshot.diskUsed) / Double(monitor.snapshot.diskTotal) : 0))", systemImage: "internaldrive")
        case .battery:
            Label(monitor.snapshot.battery.isPresent ? TAIOFormat.percent(monitor.snapshot.battery.level) : "—", systemImage: "battery.75percent")
        case .combined:
            Label("C \(TAIOFormat.percent(monitor.snapshot.cpuUsage)) · M \(TAIOFormat.percent(monitor.snapshot.memoryUsage))", systemImage: "gauge.with.dots.needle.50percent")
        }
    }
}
