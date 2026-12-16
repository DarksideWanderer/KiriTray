import AppKit
import SwiftUI
import Testing
@testable import TAIO

struct MainWindowLayoutTests {
    @MainActor @Test(arguments: [980.0, 1150.0])
    func sidebarResizesTheDetailInPlace(width: CGFloat) async throws {
        _ = NSApplication.shared
        let root = MainWindowSplitView(selection: .constant(.overview)) {
            OverviewView(selection: .constant(.overview))
                .navigationTitle(AppSection.overview.title)
        }
        let host = NSHostingController(rootView: root.frame(minWidth: 980, minHeight: 660))
        let window = NSWindow(contentViewController: host)
        defer { window.orderOut(nil) }
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        // AppKit establishes the divider and remembers the expanded width
        // only once a window is presented. Keep this test window off screen.
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.setFrame(CGRect(x: -12000, y: -9000, width: width, height: 712), display: true)
        window.orderFront(nil)
        try await Task.sleep(for: .milliseconds(100))
        host.view.layoutSubtreeIfNeeded()

        func findSplit(_ view: NSView) -> NSSplitView? {
            if let split = view as? NSSplitView { return split }
            for child in view.subviews {
                if let split = findSplit(child) { return split }
            }
            return nil
        }
        let split = try #require(findSplit(host.view))
        let controller = try #require(split.delegate as? NSSplitViewController)
        let sidebar = try #require(controller.splitViewItems.first { $0.behavior == .sidebar })
        // Both policies give identical final frames. Only the constraint-based
        // transition keeps the detail inside the window during expansion.
        #expect(sidebar.collapseBehavior == .useConstraints)
        let detail = try #require(split.arrangedSubviews.last)
        let initialWidth = detail.frame.width
        #expect(initialWidth < width)
        for collapsed in [true, false] {
            controller.toggleSidebar(nil)
            let deadline = ContinuousClock.now + .seconds(2)
            let expectedWidth = collapsed ? width : initialWidth
            var maxEdgeError: CGFloat = 0
            repeat {
                try await Task.sleep(for: .milliseconds(10))
                maxEdgeError = max(maxEdgeError, abs(detail.frame.maxX - split.bounds.maxX))
            } while ContinuousClock.now < deadline && abs(detail.frame.width - expectedWidth) >= 1
            #expect(sidebar.isCollapsed == collapsed)
            #expect(abs(window.frame.width - width) < 1)
            #expect(maxEdgeError < 1)
            #expect(abs(detail.frame.width - expectedWidth) < 1)
        }
    }
}
