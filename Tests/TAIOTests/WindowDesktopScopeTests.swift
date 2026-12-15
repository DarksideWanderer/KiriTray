import Testing
@testable import TAIO

struct WindowDesktopScopeTests {
    @Test func currentDesktopRejectsStaleAndUnknownTargets() {
        #expect(WindowDesktopScope.allows(10, currentDesktopOnly: true, visibleIDs: [10, 20]))
        #expect(!WindowDesktopScope.allows(10, currentDesktopOnly: true, visibleIDs: [20]))
        #expect(!WindowDesktopScope.allows(nil, currentDesktopOnly: true, visibleIDs: [20]))
    }
    @Test func allDesktopsAllowsOffscreenWindow() {
        #expect(WindowDesktopScope.allows(10, currentDesktopOnly: false, visibleIDs: [20]))
    }
}
