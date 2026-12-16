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
        let chinese = L10n.current.language == "zh-Hans"
        let entries: [ClipboardItem] = [
            .init(id: UUID(), createdAt: time, kind: .text, text: chinese ? "整理设计稿，确认发布清单" : "Review the sketches and release notes", isFavorite: false),
            .init(id: UUID(), createdAt: time.addingTimeInterval(-120), kind: .files, filePaths: chinese ? ["/Demo/设计稿.pdf", "/Demo/图标.png"] : ["/Demo/Sketches.pdf", "/Demo/Icon.png"], isFavorite: false),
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
            if name == "dark", CommandLine.arguments.contains("--cover") {
                let cover = try projectPreview(dashboard: root, menu: menu, chinese: chinese)
                try render(cover.environment(\.displayScale, 2),
                           scheme: .light, file: directory.appending(path: "preview.png"), highResolution: true)
            }
            print(name, size)
            precondition(size.width == 368 && size.height <= min(height, 490))
        }
    }

    // The README uses these same sample entries and real Finder actions.
    // Run from the repository root after building the app icon.
    @MainActor static func projectPreview(dashboard: some View, menu: NSMenu, chinese: Bool) throws -> some View {
        guard let icon = NSImage(contentsOfFile: ".build/AppIcon.iconset/icon_128x128@2x.png") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let ink = Color(red: 0.065, green: 0.14, blue: 0.30)
        let blue = Color(red: 0.19, green: 0.41, blue: 0.89)
        let sky = Color(red: 0.65, green: 0.84, blue: 1)
        return ZStack {
            MeshGradient(width: 3, height: 3, points: [
                [0,0], [0.5,0], [1,0], [0,0.55], [0.56,0.38], [1,0.52], [0,1], [0.5,1], [1,1]
            ], colors: [.white, sky.opacity(0.5), sky, sky, .white, blue.opacity(0.6), blue, sky, blue])
            ForEach(0..<4) { i in
                Path { p in
                    let offset = CGFloat(i * 45)
                    p.move(to: CGPoint(x: -10, y: 300 + offset))
                    p.addCurve(to: CGPoint(x: 940, y: 130 + offset),
                               control1: CGPoint(x: 200, y: 10 + offset),
                               control2: CGPoint(x: 650, y: 640 - offset))
                    p.addLine(to: CGPoint(x: 940, y: 580))
                    p.addLine(to: CGPoint(x: -10, y: 580))
                    p.closeSubpath()
                }
                .fill(LinearGradient(colors: [.white.opacity(0.7), sky.opacity(0.22), blue.opacity(0.7)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            HStack(spacing: 85) {
                VStack(spacing: 32) {
                    HStack(spacing: 7) {
                        Image(nsImage: icon).resizable().frame(width: 88, height: 88)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(AppIdentity.name).font(.system(size: 46, weight: .bold)).tracking(-1.7)
                            Text(chinese ? "原生 macOS 工具箱" : "Native macOS toolbox")
                                .font(.system(size: 16, weight: .medium)).opacity(0.8)
                        }
                        .foregroundStyle(ink)
                    }
                    VStack(spacing: 0) {
                        ForEach(menu.items.indices, id: \.self) { i in
                            let item = menu.items[i]
                            HStack(spacing: 10) {
                                if let image = item.image { Image(nsImage: image) }
                                Text(item.title).font(.system(size: 14)).lineLimit(1)
                                Spacer()
                                if item.submenu != nil { Image(systemName: "chevron.right").font(.caption.bold()) }
                            }
                            .frame(height: 27).padding(.horizontal, 9)
                        }
                    }
                    .padding(7).frame(width: 244)
                    .background(.white.opacity(0.92), in: RoundedRectangle(cornerRadius: 13))
                    .overlay(RoundedRectangle(cornerRadius: 13).stroke(.black.opacity(0.12)))
                    .shadow(color: ink.opacity(0.22), radius: 13, y: 7)
                }
                dashboard
                    .clipShape(RoundedRectangle(cornerRadius: 17))
                    .overlay(RoundedRectangle(cornerRadius: 17).stroke(.white.opacity(0.3)))
                    .shadow(color: ink.opacity(0.27), radius: 15, y: 8)
            }
        }
        .frame(width: 920, height: 544).clipped()
    }

    private final class PreviewWindow: NSWindow {
        override var backingScaleFactor: CGFloat { 2 }
    }

    @MainActor @discardableResult
    static func render(_ root: some View, scheme: ColorScheme, file: URL, highResolution: Bool = false) throws -> NSSize {
        let view = NSHostingView(rootView: root)
        let size = view.fittingSize
        let frame = NSRect(origin: .zero, size: size)
        let window = highResolution
            ? PreviewWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            : NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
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
