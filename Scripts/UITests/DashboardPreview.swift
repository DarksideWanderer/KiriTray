import SwiftUI
@testable import TAIO

// Render production views without launching the application or installing event monitors.
@main struct DashboardPreview {
    @MainActor static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        var snapshot = SystemMetricsSnapshot()
        snapshot.cpuUsage = 0.26
        snapshot.temperatures = TemperatureReadings(cpu: 43.2, gpu: 38.7, battery: 29.4)
        snapshot.memoryUsage = 0.63
        snapshot.downloadRate = 341_000
        snapshot.uploadRate = 125_000
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        let entries: [ClipboardItem] = [
            .init(id: UUID(), createdAt: time, kind: .text, text: "整理项目文档，检查窗口切换和菜单栏的显示效果。", isFavorite: false),
            .init(id: UUID(), createdAt: time.addingTimeInterval(-120), kind: .files, filePaths: ["/TAIO/设计稿.pdf", "/TAIO/图标.png"], isFavorite: false),
            .init(id: UUID(), createdAt: time.addingTimeInterval(-300), kind: .image, isFavorite: false)
        ]
        let request = FinderMenuRequest(token: "demo", action: "settings", directory: "/tmp", selected: ["/tmp/file"])
        let config = FinderMenuConfiguration(token: "demo", roots: ["/tmp"],
                                               directories: [.init(id: "test", name: "测试", path: "/tmp")])
        let menu = FinderContextMenu.make(context: request, configuration: config,
                                          target: NSObject(), selector: NSSelectorFromString("noop:"))
        // Show the actual images after TIFF serialization, without merging another extension.
        let preview = HStack(spacing: 0) {
            ForEach([false, true], id: \.self) { dark in
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(menu.items.indices, id: \.self) { index in
                        let item = menu.items[index]
                        HStack(spacing: 9) {
                            Image(nsImage: NSImage(data: item.image!.tiffRepresentation!)!)
                            Text(item.title)
                            Spacer()
                            if item.submenu != nil { Image(systemName: "chevron.right").font(.caption.bold()) }
                        }.frame(height: 25)
                    }
                }
                .padding(12).frame(width: 198)
                .background(dark ? Color(white: 0.18) : Color(white: 0.95))
                .environment(\.colorScheme, dark ? .dark : .light)
            }
        }
        try render(preview, scheme: .light, file: directory.appending(path: "finder-icons.png"))
        for (name, scheme, height) in [("light", ColorScheme.light, 900.0), ("dark", .dark, 900.0), ("small", .dark, 318.0)] {
            let root = DashboardPanel(
                displayMode: .constant(.cpu), recording: name == "small", startedAt: name == "small" ? Date() : nil, busy: false,
                recent: entries, monitoring: .constant(true), open: { _ in }, screenshot: {}, record: {}, showIcons: {}, copy: { _ in true },
                availableHeight: height
            ) { DashboardMetrics(snapshot: snapshot, uptime: 70_000) }
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, scheme)
            let size = try render(root, scheme: scheme, file: directory.appending(path: "dashboard-\(name).png"))
            print(name, size)
            precondition(size.width == 368 && size.height <= min(height, 490))
        }
    }

    @MainActor @discardableResult
    static func render(_ root: some View, scheme: ColorScheme, file: URL) throws -> NSSize {
        let view = NSHostingView(rootView: root)
        let size = view.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        window.contentView = view
        view.frame = NSRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: file)
        return size
    }
}
