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
        .onAppear { MixerStatusItem.shared.setDashboardVisible(true) }
        .onDisappear { MixerStatusItem.shared.setDashboardVisible(false) }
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
            Label(AppIdentity.name, systemImage: "gauge.with.dots.needle.50percent")
        case .cpu, .combined, .temperature:
            let snapshot = monitor.snapshot
            let mode = preferences.displayMode
            Image(nsImage: StatusMeter.image(mode: mode, snapshot: snapshot))
                .accessibilityLabel(Text(StatusMeter.description(mode: mode, snapshot: snapshot)))
        case .memory:
            Text(verbatim: "M \(TAIOFormat.percent(monitor.snapshot.memoryUsage))")
        case .network:
            Text(verbatim: "↓ \(TAIOFormat.speed(monitor.snapshot.downloadRate))")
        case .disk:
            Text(verbatim: "D \(TAIOFormat.percent(monitor.snapshot.diskTotal > 0 ? Double(monitor.snapshot.diskUsed) / Double(monitor.snapshot.diskTotal) : 0))")
        case .battery:
            Text(verbatim: monitor.snapshot.battery.isPresent ? TAIOFormat.percent(monitor.snapshot.battery.level) : "—")
        }
    }
}

/// A single template image keeps the menu item the same width as readings change.
/// MenuBarExtra may discard the text in an icon-and-title Label on macOS.
enum StatusMeter {
    private static func columns(_ mode: TAIMenuBarDisplayMode, _ snapshot: SystemMetricsSnapshot) -> [(String, String)] {
        var result = [(String, String)]()
        if mode != .temperature { result.append(("CPU", TAIOFormat.percent(snapshot.cpuUsage))) }
        result.append((mode == .temperature ? "CPU" : "TEMP", TAIOFormat.temperature(snapshot.temperatures.cpu)))
        if mode == .combined { result.append(("MEM", TAIOFormat.percent(snapshot.memoryUsage))) }
        return result
    }

    static func description(mode: TAIMenuBarDisplayMode, snapshot: SystemMetricsSnapshot) -> String {
        columns(mode, snapshot).map { $0.0 + " " + $0.1 }.joined(separator: ", ")
    }

    static func image(mode: TAIMenuBarDisplayMode, snapshot: SystemMetricsSnapshot) -> NSImage {
        let items = columns(mode, snapshot)
        let width: CGFloat = 36
        let size = NSSize(width: width * CGFloat(items.count), height: 20)
        let image = NSImage(size: size, flipped: true) { _ in
            let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
            let captionFont = NSFont.systemFont(ofSize: 7.5, weight: .medium)
            func draw(_ text: String, _ font: NSFont, _ center: CGFloat, _ y: CGFloat, _ opacity: CGFloat) {
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black.withAlphaComponent(opacity)]
                let x = center - text.size(withAttributes: attrs).width / 2
                text.draw(at: NSPoint(x: x.rounded(), y: y), withAttributes: attrs)
            }
            for (index, item) in items.enumerated() {
                let center = width * (CGFloat(index) + 0.5)
                draw(item.1, valueFont, center, -1, 1)
                draw(item.0, captionFont, center, 10.5, 0.8)
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = description(mode: mode, snapshot: snapshot)
        return image
    }
}
