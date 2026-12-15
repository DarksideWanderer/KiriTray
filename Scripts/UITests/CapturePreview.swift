import SwiftUI
@testable import TAIO

/// Render the production launcher directly, without starting any services.
@main enum CapturePreview {
    @MainActor static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        for (name, dark, recording) in [("light", false, false), ("dark", true, false), ("recording", true, true)] {
            let root = CaptureLauncher(recording: recording, busy: false, preset: 0, delay: .constant(0),
                                       location: ScreenshotSaveLocation(), screenshot: {}, record: {})
                .frame(width: 760, height: 430)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, dark ? .dark : .light)
            let view = NSHostingView(rootView: root)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: directory.appending(path: "capture-\(name).png"))
        }
    }
}
