import AppKit
import Testing
@testable import TAIO

struct MenuSurfaceTests {
    @Test func idleAndSuspendedHaveNoIconWork() {
        var policy = MenuBarRefreshPolicy(monitoring: true)
        #expect(policy.interval == 30)
        #expect(policy.icons == .none)
        policy.monitoring = false
        #expect(policy.interval == nil)
        policy.requested = true
        #expect(policy.interval == 1)
        policy.suspended = true
        policy.inspector = true
        policy.panel = true
        #expect(policy.interval == nil)
        #expect(policy.icons == .none)
    }

    @Test func panelAndInspectorControlTheCaptureScopeEvenWhenPaused() {
        var policy = MenuBarRefreshPolicy(monitoring: false, panel: true)
        #expect(policy.interval == 2)
        #expect(policy.icons == .hidden)
        policy.inspector = true
        #expect(policy.icons == .all)
        policy.panel = false
        #expect(policy.interval == 5)
        policy.inspector = false
        #expect(policy.interval == nil)
        #expect(policy.icons == .none)
    }

    @Test func eventsCoalesceWithoutBypassingLayoutBackoff() {
        var policy = MenuBarRefreshPolicy(monitoring: true, needsCheck: true)
        #expect(policy.interval == 1)
        policy.retryAfter = 120
        #expect(policy.interval == 120)
        policy.inspector = true
        #expect(policy.interval == 5)
        policy.inspector = false
        #expect(policy.interval == 120)
        policy.retryAfter = -5
        #expect(policy.interval == 1)
    }

    @Test func requiresConsistentDriftAfterAWorkspaceChange() {
        var drift = MenuBarDrift()
        let samples = [drift.confirm(["a", "b"]), drift.confirm(["b", "a"]), drift.confirm(["b", "a"])]
        #expect(samples == [false, false, true])
        drift.reset()
        let reset = [drift.confirm(["b", "a"]), drift.confirm(nil), drift.confirm(nil)]
        #expect(reset == [false, false, false])
    }

    @Test func iconTargetsChangeWhenAPIDOrSizeChanges() {
        let size = CGSize(width: 18, height: 24)
        let target = MenuBarIconCapture.Target(pid: 123, window: 4, size: size)
        #expect(target != MenuBarIconCapture.Target(pid: 124, window: 4, size: size))
        #expect(target != MenuBarIconCapture.Target(pid: 123, window: 5, size: size))
        #expect(target != MenuBarIconCapture.Target(pid: 123, window: 4, size: .zero))
    }

    @Test @MainActor func finderUsesBoundedNonTemplateArtworkAtBothScales() throws {
        for icon in MenuIcon.allCases {
            let image = icon.image
            #expect(image === icon.image)
            #expect(!image.isTemplate)
            #expect(image.size == CGSize(width: 16, height: 16))
            #expect(image.representations.map(\.pixelsWide).sorted() == [16, 32])
            let tiff = try #require(image.tiffRepresentation)
            let copy = try #require(NSImage(data: tiff))
            #expect(copy.size == image.size)
            for rep in image.representations {
                let bitmap = try #require(rep as? NSBitmapImageRep)
                var bright = 0
                for y in 0..<bitmap.pixelsHigh {
                    for x in 0..<bitmap.pixelsWide {
                        if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                           color.alphaComponent > 0.8, min(color.redComponent, color.greenComponent, color.blueComponent) > 0.83 {
                            bright += 1
                        }
                    }
                }
                #expect(bright > 3, "Missing light glyph on \(icon.rawValue) at \(bitmap.pixelsWide) px")
            }
        }
    }

    @Test @MainActor func finderMenuAndEveryNestedCommandHaveImages() {
        let request = FinderMenuRequest(token: "test", action: "settings", directory: "/tmp", selected: ["/tmp/file"])
        let config = FinderMenuConfiguration(token: "test", roots: ["/tmp"], directories: [.init(id: "id", name: "测试", path: "/tmp")])
        for registry in [nil, FinderMenuActionRegistry()] {
            let menu = FinderContextMenu.make(context: request, configuration: config, target: NSObject(),
                                               selector: NSSelectorFromString("noop:"), registry: registry)
            func check(_ menu: NSMenu) {
                for item in menu.items {
                    #expect(item.image != nil)
                    if let nested = item.submenu { check(nested) }
                }
            }
            check(menu)
        }
    }

    @Test func dashboardBoundsPreviewWithoutTruncatingPayload() {
        let contents = "第一行\n第二行 " + String(repeating: "文", count: 300_000)
        let text = ClipboardItem(id: UUID(), createdAt: .now, kind: .text, text: contents, isFavorite: false)
        #expect(text.panelTitle.count <= 120)
        #expect(text.panelTitle.hasPrefix("第一行 第二行"))
        #expect(text.text == contents)
        let files = ClipboardItem(id: UUID(), createdAt: .now, kind: .files, filePaths: ["/a/one", "/a/two"], isFavorite: false)
        #expect(files.panelTitle == L10n.tr("and.others.total", "one", "2"))
    }
}

extension MenuSurfaceTests {
    @Test @MainActor func schedulerCoalescesEarlierDeadlinesAndDisarmsWhenPaused() throws {
        let scheduler = MenuBarRefreshScheduler()
        var policy = MenuBarRefreshPolicy(monitoring: true)
        scheduler.schedule(policy) {}
        let idle = try #require(scheduler.next)
        policy.needsCheck = true
        scheduler.schedule(policy, earlierOnly: true) {}
        let first = try #require(scheduler.next)
        #expect(first < idle)
        for _ in 0..<20 { scheduler.schedule(policy, earlierOnly: true) {} }
        #expect(scheduler.next == first)
        policy.monitoring = false
        scheduler.schedule(policy) {}
        #expect(scheduler.next == nil)
    }

    @Test @MainActor func deniedCaptureAndEmptyTargetsDoNotStartAWorker() {
        var checks = 0
        let capture = MenuBarIconCapture(captureAllowed: { checks += 1; return false })
        let fixture = ManagedMenuBarItem(id: "test", title: "fixture", applicationName: "Fixture",
                                         help: nil, originalPosition: .zero, size: .init(width: 20, height: 24),
                                         positionSettable: false, ownerPID: 0, windowID: 0, element: nil)
        var publications = 0
        capture.update([]) { images in
            publications += 1
            #expect(images.isEmpty)
        }
        #expect(checks == 0)
        capture.update([fixture]) { images in
            publications += 1
            #expect(images.isEmpty)
        }
        #expect(checks == 1)
        #expect(publications == 2)
    }
}

extension MenuSurfaceTests {
    @Test @MainActor func hiddenIconStripFitsItsButtonsAndClampsToTheCurrentDisplay() {
        let screen = CGRect(x: -800, y: -50, width: 800, height: 600)
        func frame(_ count: Int, anchor: CGFloat = -400, position: MenuBarDisplayBarPosition = .top) -> CGRect {
            let items = (0..<count).map {
                ManagedMenuBarItem(id: String($0), title: "Icon", applicationName: "Fixture", help: nil,
                                   originalPosition: nil, size: CGSize(width: $0 == 1 ? 32 : 24, height: 22),
                                   positionSettable: false, ownerPID: 0, windowID: nil, element: nil)
            }
            let strip = MenuBarIconStrip(items: items, images: [:], fallbackIcon: { _ in nil }, activate: { _ in })
            return strip.panelFrame(in: screen, position: position, anchor: anchor)
        }
        #expect(frame(1).width == 38)
        #expect(frame(2).size == CGSize(width: 72, height: 34))
        #expect(frame(2).midX == -400)
        #expect(frame(2).maxY == screen.maxY - 6)
        #expect(frame(0).width > 0)
        #expect(frame(2, anchor: 0).maxX == screen.maxX - 12)
        #expect(frame(2, anchor: -800, position: .bottom).minY == screen.minY + 6)
        #expect(frame(50).width == screen.width - 24)
    }

    @Test @MainActor func hiddenIconStripDismissesOnlyForOutsideClicks() throws {
        _ = NSApplication.shared
        let rect = CGRect(x: 100, y: 100, width: 72, height: 34)
        let panel = MenuBarDisplayPanel(contentRect: rect, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        let other = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        func event(_ type: NSEvent.EventType, in window: NSWindow) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: 12, y: 15), modifierFlags: [],
                                            timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                            eventNumber: 1, clickCount: 1, pressure: 1))
        }
        for type in [NSEvent.EventType.leftMouseDown, .rightMouseDown, .otherMouseDown] {
            let inside = try event(type, in: panel)
            let outside = try event(type, in: other)
            #expect(!panel.shouldDismiss(for: inside, toggle: nil))
            #expect(panel.shouldDismiss(for: outside, toggle: nil))
            #expect(panel.shouldDismiss(for: outside, toggle: other) == (type != .leftMouseDown))
        }
        let release = try event(.leftMouseUp, in: other)
        #expect(!panel.shouldDismiss(for: release, toggle: nil))
    }

    @Test @MainActor func hiddenIconStripCancelsDismissalOnReentryAndRespectsKeepOpen() async throws {
        final class CloseSpy: NSObject, NSWindowDelegate {
            var count = 0
            func windowWillClose(_ notification: Notification) { count += 1 }
        }
        _ = NSApplication.shared
        let spy = CloseSpy()
        let panel = MenuBarDisplayPanel(contentRect: CGRect(x: -9999, y: -9999, width: 72, height: 34),
                                        styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.delegate = spy
        panel.scheduleDismiss(after: 0.01)
        panel.scheduleDismiss(after: 3, pointer: .inside)
        try await Task.sleep(for: .milliseconds(50))
        #expect(spy.count == 0)
        panel.scheduleDismiss(after: 3, pointer: .outside)
        try await Task.sleep(for: .milliseconds(30))
        panel.scheduleDismiss(after: 3, pointer: .inside)
        try await Task.sleep(for: .milliseconds(350))
        #expect(spy.count == 0)
        panel.scheduleDismiss(after: 0, pointer: .outside)
        try await Task.sleep(for: .milliseconds(350))
        #expect(spy.count == 0)
        panel.scheduleDismiss(after: 3, pointer: .outside)
        try await Task.sleep(for: .milliseconds(450))
        #expect(spy.count == 1)
    }
}
