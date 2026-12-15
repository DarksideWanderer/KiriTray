import CoreGraphics
import Testing
@testable import TAIO

struct FinderMousePolicyTests {
    func configured() -> FinderMousePolicy {
        var policy = FinderMousePolicy()
        policy.enabled = true; policy.finderFrontmost = true; policy.modifierMenu = true
        return policy
    }
    @Test func keyboardAlwaysPassesEvenWhileMenuIsPending() {
        var policy = configured()
        #expect(policy.handle(type: .rightMouseDown, flags: .maskShift, button: 1, tagged: false) == .open)
        for type: CGEventType in [.keyDown, .keyUp, .flagsChanged] {
            #expect(policy.handle(type: type, flags: .maskShift, button: 1, tagged: false) == .pass)
        }
    }
    @Test func onlyMatchingMouseReleaseIsConsumed() {
        var policy = configured()
        #expect(policy.handle(type: .rightMouseDown, flags: .maskShift, button: 1, tagged: false) == .open)
        #expect(policy.handle(type: .otherMouseUp, flags: [], button: 2, tagged: false) == .pass)
        #expect(policy.handle(type: .rightMouseUp, flags: [], button: 1, tagged: false) == .consume)
        #expect(policy.handle(type: .rightMouseUp, flags: [], button: 1, tagged: false) == .pass)
    }
    @Test func normalRightClickAndNonFinderInputRemainUntouched() {
        var policy = configured()
        #expect(policy.handle(type: .rightMouseDown, flags: [], button: 1, tagged: false) == .pass)
        policy.finderFrontmost = false
        #expect(policy.handle(type: .rightMouseDown, flags: .maskShift, button: 1, tagged: false) == .pass)
        policy.finderFrontmost = true; policy.busy = true
        #expect(policy.handle(type: .rightMouseDown, flags: .maskShift, button: 1, tagged: false) == .pass)
    }
    @Test func syntheticInputNeverTriggersMenuAndMiddleClickIsExplicit() {
        var policy = configured()
        #expect(policy.handle(type: .rightMouseDown, flags: .maskShift, button: 1, tagged: true) == .pass)
        #expect(policy.handle(type: .otherMouseDown, flags: [], button: 2, tagged: false) == .pass)
        policy.middleClick = true
        #expect(policy.handle(type: .otherMouseDown, flags: [], button: 2, tagged: false) == .open)
        #expect(policy.handle(type: .otherMouseUp, flags: [], button: 2, tagged: false) == .consume)
    }
}
