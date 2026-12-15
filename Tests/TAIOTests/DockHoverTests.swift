import AppKit
import Testing
@testable import TAIO

struct DockHoverTests {
    @Test func outsidePressPreventsDelayedReentry() {
        for type in [NSEvent.EventType.rightMouseDown, .leftMouseDown] {
            var policy = DockHoverPolicy()
            let modifiers: NSEvent.ModifierFlags = type == .leftMouseDown ? .control : []
            let dismissed = policy.press(type, modifiers: modifiers, insidePreview: false, now: 2)
            #expect(dismissed)
            #expect(!policy.allowsHover(now: 2.4, buttons: 0, modifiers: []))
            #expect(!policy.allowsHover(now: 5, buttons: 1, modifiers: []))
            #expect(!policy.allowsHover(now: 5, buttons: 0, modifiers: .control))
            #expect(policy.allowsHover(now: 5, buttons: 0, modifiers: []))
        }
    }

    @Test func previewKeepsItsOwnClick() {
        var policy = DockHoverPolicy()
        let dismissedInside = policy.press(.rightMouseDown, modifiers: [], insidePreview: true, now: 1)
        #expect(!dismissedInside)
        #expect(policy.allowsHover(now: 1.1, buttons: 0, modifiers: []))
        let dismissedOutside = policy.press(.leftMouseDown, modifiers: [], insidePreview: false, now: 2)
        #expect(dismissedOutside)
        #expect(!policy.allowsHover(now: 2.05, buttons: 0, modifiers: []))
    }

    @Test func nativeMenuOutranksPreviewAndPreventsReopening() {
        let level = Int(CGWindowLevelForKey(.popUpMenuWindow))
        #expect(DockHoverPolicy.previewLevel.rawValue < level)
        #expect(DockHoverPolicy.previewLevel.rawValue > Int(CGWindowLevelForKey(.dockWindow)))
        let menu = kCGWindowLayer as String
        #expect(DockHoverPolicy.hasMenu([[menu: level]]))
        #expect(!DockHoverPolicy.hasMenu([[menu: level, kCGWindowAlpha as String: 0.0], [menu: 0]]))
    }
}
