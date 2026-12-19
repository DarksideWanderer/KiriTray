import Testing
import Foundation
import AppKit
@testable import TAIO

private final class IBarKeyboardFixture: @unchecked Sendable {
    private let lock = NSLock()
    private var time: TimeInterval = 0
    private var state: MenuBarKeyboardState
    init(state: MenuBarKeyboardState = .init()) { self.state = state }
    func read() -> (TimeInterval, MenuBarKeyboardState) {
        lock.lock(); defer { lock.unlock() }
        return (time, state)
    }
    func update(time: TimeInterval? = nil, state: MenuBarKeyboardState? = nil) {
        lock.lock(); defer { lock.unlock() }
        if let time { self.time = time }
        if let state { self.state = state }
    }
}

struct MenuBarPolicyTests {
    @Test @MainActor func menuBarEventFactoryRejectsKeyboardAndSharedHIDSources() throws {
        let source = try #require(MenuBarMouseEvents.source())
        #expect(source.sourceStateID != .hidSystemState)
        #expect(source.sourceStateID != .combinedSessionState)
        let otherSource = try #require(MenuBarMouseEvents.source())
        #expect(source.sourceStateID != otherSource.sourceStateID)
        for type: CGEventType in [.keyDown, .keyUp, .flagsChanged, .mouseMoved] {
            #expect(MenuBarMouseEvents.make(type, at: .zero, source: source, windowID: 123, pid: 456) == nil)
        }
        let shared = try #require(CGEventSource(stateID: .hidSystemState))
        #expect(MenuBarMouseEvents.make(.leftMouseDown, at: .zero, source: shared, windowID: 123, pid: 456) == nil)
        let session = try #require(CGEventSource(stateID: .combinedSessionState))
        #expect(MenuBarMouseEvents.make(.leftMouseDown, at: .zero, source: session, windowID: 123, pid: 456) == nil)
        for type: CGEventType in [.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
            let mouse = try #require(MenuBarMouseEvents.make(type, at: CGPoint(x: 16000, y: 11), source: source, windowID: 123, pid: 456))
            #expect(mouse.type == type)
            #expect(mouse.flags.contains(.maskCommand))
            #expect(mouse.getIntegerValueField(.eventSourceUserData) == MenuBarInteraction.eventTag)
            #expect(mouse.getIntegerValueField(.eventTargetUnixProcessID) == 456)
        }
        let click = try #require(MenuBarMouseEvents.make(.leftMouseDown, at: .zero, source: source, windowID: 123, pid: 456, command: false))
        #expect(click.flags.isEmpty)
    }

    @Test func browserMaintenanceWaitsForApplicationSwitchEvenDuringRestore() {
        for id in ["com.google.Chrome", "com.google.Chrome.beta", "com.apple.Safari", "org.mozilla.firefox", nil] {
            #expect(MenuBarPointerPolicy.deferMaintenance(frontmost: id))
        }
        #expect(!MenuBarPointerPolicy.deferMaintenance(frontmost: "com.apple.finder"))
        #expect(MenuBarMouseEvents.source()?.localEventsSuppressionInterval == 0)
        var policy = MenuBarRefreshPolicy(monitoring: true, requested: true, needsCheck: true, deferredForBrowser: true)
        #expect(policy.interval == 30)
        policy.inspector = true
        #expect(policy.interval == 5)
        policy.inspector = false
        policy.monitoring = false
        #expect(policy.interval == nil)
        policy.deferredForBrowser = false
        #expect(policy.interval == 1)
    }

    @Test func unchangedPointerIsNeverWarped() {
        let origin = CGPoint(x: -150, y: 24)
        let current = CGPoint(x: -140, y: 20)
        let delta = CGPoint(x: 10, y: -4)
        #expect(MenuBarPointerPolicy.restoration(origin: origin, delta: .zero, current: origin) == nil)
        #expect(MenuBarPointerPolicy.restoration(origin: origin, delta: delta, current: current) == nil)
        #expect(MenuBarPointerPolicy.restoration(origin: origin, delta: delta, current: .zero) == current)
    }

    private func entry(_ id: String, _ x: Double, _ mode: MenuBarVisibilityMode) -> MenuBarLayoutPolicy.Entry {
        .init(id: id, frame: .init(x: x, y: 0, width: 25, height: 24), mode: mode)
    }
    private let boundary = CGRect(x: 300, y: 0, width: 20, height: 24)

    @Test @MainActor func onlyExternalCommandReleaseNearStatusItemsSuggestsRechecking() throws {
        func suggests(_ point: CGPoint, type: CGEventType = .leftMouseUp, flags: CGEventFlags = .maskCommand,
                      tag: Int64 = 0) throws -> Bool {
            let cg = try #require(CGEvent(mouseEventSource: nil, mouseType: type,
                                          mouseCursorPosition: point, mouseButton: .left))
            cg.flags = flags
            cg.setIntegerValueField(.eventSourceUserData, value: tag)
            let event = try #require(NSEvent(cgEvent: cg))
            return MenuBarInteraction.suggestsLayoutChange(event, divider: boundary)
        }
        let status = CGPoint(x: 345, y: 12)
        #expect(try suggests(status))
        #expect(try !suggests(status, flags: []))
        #expect(try !suggests(status, type: .leftMouseDown))
        #expect(try !suggests(status, tag: MenuBarInteraction.eventTag))
        #expect(try !suggests(CGPoint(x: 50, y: 12)))
        #expect(try !suggests(CGPoint(x: 345, y: 50)))
    }

    @Test func correctlyPlacedIconsDoNotCauseContinuousDragging() {
        #expect(MenuBarLayoutPolicy.nextMove([entry("hidden", 200, .hidden), entry("shown", 350, .visible)], boundary: boundary) == nil)
    }

    @Test func visibleIconInHiddenSectionIsRescuedBeforeCollapsing() {
        let move = MenuBarLayoutPolicy.nextMove([entry("hidden", 200, .hidden), entry("shown", 250, .visible)], boundary: boundary)
        #expect(move?.id == "shown")
        #expect((move?.target.x ?? 0) > boundary.maxX)
    }

    @Test func hiddenIconInVisibleSectionMovesLeft() {
        let move = MenuBarLayoutPolicy.nextMove([entry("hidden", 400, .hidden), entry("shown", 350, .visible)], boundary: boundary)
        #expect(move?.id == "hidden")
        #expect((move?.target.x ?? 500) < boundary.minX)
    }

    @Test func reversedUserOrderProducesOneTargetedMove() {
        let move = MenuBarLayoutPolicy.nextMove([entry("a", 420, .visible), entry("b", 350, .visible)], boundary: boundary)
        #expect(move?.id == "a")
        #expect(move?.target.x == 348)
    }

    @Test func separatesSectionsWithoutChangingUserOrderWithinEachSection() {
        let result = MenuBarLayoutPolicy.ordered(["visibleA", "hiddenB", "always", "hiddenA", "visibleB"], modes: ["hiddenB": .hidden, "hiddenA": .hidden, "always": .alwaysHidden])
        #expect(result == ["always", "hiddenB", "hiddenA", "visibleA", "visibleB"])
    }

    @Test func userCanReorderWithinGroupWithoutCrossingSectionBoundaries() {
        let modes: [String: MenuBarVisibilityMode] = ["a": .alwaysHidden, "h1": .hidden, "h2": .hidden]
        let result = MenuBarLayoutPolicy.reordered(["a", "h1", "h2", "v"], moving: "h2", relativeTo: "h1", after: false, modes: modes)
        #expect(result == ["a", "h2", "h1", "v"])
        #expect(MenuBarLayoutPolicy.ordered(result, modes: modes) == result)
    }

    @Test func crossGroupDropCannotChangeOrderOrVisibility() {
        let ids = ["a", "h", "v"]
        let modes: [String: MenuBarVisibilityMode] = ["a": .alwaysHidden, "h": .hidden]
        #expect(MenuBarLayoutPolicy.reordered(ids, moving: "v", relativeTo: "a", after: false, modes: modes) == ids)
        #expect(MenuBarLayoutPolicy.reordered(ids, moving: "h", relativeTo: "v", after: true, modes: modes) == ids)
    }

    @Test func repeatedFailuresBackOffAndRemainBounded() {
        #expect((1...8).map { MenuBarRetryPolicy.delay(failures: $0) } == [5, 15, 30, 60, 120, 300, 300, 300])
        #expect(MenuBarRetryPolicy.delay(failures: 0) == 5)
        #expect(MenuBarRetryPolicy.delay(failures: 1_000) == 300)
    }

    @Test func persistentDisplayOverlaysDoNotKeepMenusOpen() {
        #expect(MenuBarRetryPolicy.isPopupMenu(layer: Int(CGWindowLevelForKey(.popUpMenuWindow))))
        #expect(!MenuBarRetryPolicy.isPopupMenu(layer: 1000))
        #expect(!MenuBarRetryPolicy.isPopupMenu(layer: 2_147_483_629))
    }

    @Test @MainActor func syntheticMouseEventsDoNotCountAsUserActivity() throws {
        let tracker = MenuBarInteraction(keyboardState: { MenuBarKeyboardState() })
        let cg = try #require(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: .zero, mouseButton: .left))
        cg.setIntegerValueField(.eventSourceUserData, value: MenuBarInteraction.eventTag)
        cg.setIntegerValueField(.mouseEventDeltaX, value: 900)
        tracker.observe(try #require(NSEvent(cgEvent: cg)))
        #expect(tracker.revision == 0)
        #expect(tracker.pointerTravel == .zero)
    }

    @Test @MainActor func realMovementIsPreservedForCursorRestoration() throws {
        let tracker = MenuBarInteraction(keyboardState: { MenuBarKeyboardState() })
        let cg = try #require(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: .zero, mouseButton: .left))
        cg.setIntegerValueField(.eventSourceUserData, value: 0)
        cg.setIntegerValueField(.mouseEventDeltaX, value: 12)
        cg.setIntegerValueField(.mouseEventDeltaY, value: -7)
        tracker.observe(try #require(NSEvent(cgEvent: cg)))
        #expect(tracker.revision == 1)
        #expect(tracker.pointerTravel == CGPoint(x: 12, y: -7))
        #expect(!tracker.isIdle)
    }

    @Test func showingAnItemTakesPriorityOverHidingOthers() {
        let move = MenuBarLayoutPolicy.nextMove([entry("hide", 400, .hidden), entry("show", 100, .visible)], boundary: boundary)
        #expect(move?.id == "show")
    }

    @Test func partiallyCoveredVisibleItemIsNotSynchronized() {
        let overlap = entry("show", 315, .visible)
        #expect(!MenuBarLayoutPolicy.isSynchronized([overlap], boundary: boundary))
        #expect(MenuBarLayoutPolicy.nextMove([overlap], boundary: boundary)?.id == "show")
    }

    @Test func collapsedBoundaryMustPreserveOrderAndFullVisibility() {
        let collapsed = CGRect(x: -4_800, y: 0, width: 5_000, height: 24)
        let correct = [entry("a", -4_900, .alwaysHidden), entry("h", -4_850, .hidden), entry("v", 220, .visible)]
        #expect(MenuBarLayoutPolicy.isSynchronized(correct, boundary: collapsed))
        #expect(!MenuBarLayoutPolicy.isSynchronized([correct[1], correct[0], correct[2]], boundary: collapsed))
        #expect(!MenuBarLayoutPolicy.isSynchronized([entry("v", 190, .visible)], boundary: collapsed))
    }

    @Test @MainActor func syntheticCommandDoesNotReplaceReadOnlyPhysicalModifiers() throws {
        let tracker = MenuBarInteraction(keyboardState: { MenuBarKeyboardState(flags: .maskShift) })
        let real = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 56, keyDown: true))
        real.type = .flagsChanged
        real.flags = .maskShift
        tracker.observe(try #require(NSEvent(cgEvent: real)))
        let synthetic = try #require(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: .zero, mouseButton: .left))
        synthetic.flags = .maskCommand
        synthetic.setIntegerValueField(.eventSourceUserData, value: MenuBarInteraction.eventTag)
        tracker.observe(try #require(NSEvent(cgEvent: synthetic)))
        #expect(tracker.modifierFlags == .maskShift)
    }

    @Test @MainActor func keyboardEventsNeverEnterIBarMouseTracking() throws {
        let fixture = IBarKeyboardFixture()
        let tracker = MenuBarInteraction(clock: { fixture.read().0 }, keyboardState: { fixture.read().1 })
        fixture.update(time: 2)
        #expect(tracker.isIdle)
        #expect(MenuBarInteraction.mouseEvents.intersection([.keyDown, .keyUp, .flagsChanged]).isEmpty)
        for type in [CGEventType.keyDown, .keyUp, .flagsChanged] {
            let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: type == .keyDown))
            event.type = type
            tracker.observe(try #require(NSEvent(cgEvent: event)))
        }
        #expect(tracker.revision == 0)
        #expect(tracker.isIdle)
    }

    @Test func inputDelayTracksActualRemainingTimeWithoutExtendingTheWait() {
        let fixture = IBarKeyboardFixture()
        let tracker = MenuBarInteraction(clock: { fixture.read().0 }, keyboardState: { fixture.read().1 })
        fixture.update(time: 0.8)
        #expect(abs(tracker.remainingIdleDelay - 0.4) < 0.001)
        fixture.update(time: 1.3, state: .init(idleSeconds: 0.9))
        #expect(abs(tracker.remainingIdleDelay - 0.3) < 0.001)
        fixture.update(time: 1.6, state: .init(idleSeconds: 1.2))
        #expect(tracker.remainingIdleDelay == 0)
        tracker.beginObservation()
        #expect(tracker.remainingIdleDelay == 1.2)
    }

    @Test func readOnlyKeyboardActivityPreservesLayoutInterruptionAndIdleGuard() {
        let fixture = IBarKeyboardFixture(state: .init(down: .max, up: 10, modifiers: 20))
        let tracker = MenuBarInteraction(clock: { fixture.read().0 }, keyboardState: { fixture.read().1 })
        fixture.update(time: 2)
        #expect(tracker.isIdle)
        #expect(tracker.revision == 0)
        // A physical down counter can wrap; it still interrupts an old plan.
        fixture.update(state: .init(down: 0, up: 10, modifiers: 20, idleSeconds: 0))
        #expect(tracker.revision == 1)
        #expect(!tracker.isIdle)
        fixture.update(state: .init(down: 0, up: 11, modifiers: 21, flags: .maskShift, idleSeconds: 1))
        #expect(tracker.revision == 3)
        #expect(tracker.modifierFlags == .maskShift)
        #expect(!tracker.isIdle)
        fixture.update(state: .init(down: 0, up: 11, modifiers: 21, idleSeconds: 1.2))
        #expect(tracker.isIdle)
        fixture.update(state: .init(idleSeconds: .nan))
        #expect(!tracker.isIdle)
    }

    @Test func editingFirstItemToLastMovesOnlyThatItem() {
        let desired = [entry("b", 400, .visible), entry("c", 450, .visible), entry("a", 350, .visible)]
        let move = MenuBarLayoutPolicy.editedItemMove("a", entries: desired, boundary: boundary)
        #expect(move?.id == "a")
        #expect(move?.target.x == 477)
    }

    @Test func showingItemTargetsFinalSlotInsteadOfSectionStart() {
        let desired = [entry("b", 350, .visible), entry("show", -3000, .visible), entry("c", 450, .visible)]
        #expect(MenuBarLayoutPolicy.editedItemMove("show", entries: desired, boundary: boundary)?.target.x == 448)
    }

    @Test func correctlyPlacedEditedItemDoesNotMoveAgain() {
        let desired = [entry("b", 350, .visible), entry("a", 400, .visible)]
        #expect(MenuBarLayoutPolicy.editedItemMove("a", entries: desired, boundary: boundary) == nil)
    }

    @Test func editedItemCrossesBoundaryEvenWhenNeighboursAreMisplaced() {
        let hide = [entry("edited", 450, .hidden), entry("neighbour", 500, .hidden)]
        #expect((MenuBarLayoutPolicy.editedItemMove("edited", entries: hide, boundary: boundary)?.target.x ?? 999) < boundary.minX)
        let show = [entry("neighbour", -5000, .visible), entry("edited", -5100, .visible)]
        #expect((MenuBarLayoutPolicy.editedItemMove("edited", entries: show, boundary: boundary)?.target.x ?? -999) > boundary.maxX)
    }

    @Test func retinaCropPreservesMenuBarPointSize() throws {
        for scale in [1, 2] {
            let context = try #require(CGContext(data: nil, width: 40 * scale, height: 60 * scale, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 10 * scale, y: 20 * scale, width: 16 * scale, height: 18 * scale))
            let source = try #require(context.makeImage())
            let cropped = LegacyWindowImageCapture.trimmedSnapshot(source, logicalSize: CGSize(width: 40, height: 60))
            #expect(cropped.logicalSize == CGSize(width: 16, height: 18))
        }
    }

    @Test func iconFingerprintDetectsPixelAndPointSizeChanges() throws {
        let context = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let first = try #require(context.makeImage())
        let size = CGSize(width: 4, height: 4)
        let snapshot = LegacyWindowImageCapture.trimmedSnapshot(first, logicalSize: size)
        #expect(snapshot.fingerprint == LegacyWindowImageCapture.trimmedSnapshot(first, logicalSize: size).fingerprint)
        #expect(snapshot.fingerprint != LegacyWindowImageCapture.trimmedSnapshot(first, logicalSize: CGSize(width: 2, height: 2)).fingerprint)
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        let changed = try #require(context.makeImage())
        #expect(snapshot.fingerprint != LegacyWindowImageCapture.trimmedSnapshot(changed, logicalSize: size).fingerprint)
    }

    @Test func appExitingDoesNotLoseSavedPosition() {
        let saved = ["a", "b", "c"]
        let afterExit = MenuBarLayoutPolicy.merge(saved: saved, discovered: ["c", "a"])
        let afterRelaunch = MenuBarLayoutPolicy.merge(saved: afterExit, discovered: ["c", "a", "b", "new"])
        #expect(afterRelaunch == ["a", "b", "c", "new"])
    }

    @Test func discoveryNeverDuplicatesIdentity() {
        #expect(MenuBarLayoutPolicy.merge(saved: ["a", "a"], discovered: ["a", "b", "b"]) == ["a", "b"])
    }

    @Test func newItemsDefaultToVisibleSection() {
        #expect(MenuBarLayoutPolicy.ordered(["new", "hidden"], modes: ["hidden": .hidden]) == ["hidden", "new"])
    }
    @Test func staleGeometryMustBeReplannedBeforeRetry() {
        let frame = CGRect(x: 200, y: 0, width: 24, height: 24)
        #expect(MenuBarRetryPolicy.matchesSource(frame, expectedCenter: CGPoint(x: 212, y: 12)))
        #expect(!MenuBarRetryPolicy.matchesSource(frame, expectedCenter: CGPoint(x: 180, y: 12)))
        #expect(!MenuBarRetryPolicy.matchesSource(frame, expectedCenter: CGPoint(x: 212, y: 40)))
        #expect(!MenuBarRetryPolicy.matchesSource(.zero, expectedCenter: .zero))
    }

    @Test func excludesOffscreenAuxiliaryWindowButKeepsCollapsedIcons() {
        #expect(MenuBarRetryPolicy.isLayoutCandidate(CGRect(x: 1000, y: 0, width: 38, height: 60), onScreen: false, hasName: true))
        #expect(!MenuBarRetryPolicy.isLayoutCandidate(CGRect(x: 0, y: 0, width: 38, height: 60), onScreen: false))
        #expect(!MenuBarRetryPolicy.isLayoutCandidate(CGRect(x: 0, y: 0, width: 38, height: 60), onScreen: false, hasName: true))
        #expect(MenuBarRetryPolicy.isLayoutCandidate(CGRect(x: -5000, y: 0, width: 38, height: 60), onScreen: false))
        #expect(MenuBarRetryPolicy.isLayoutCandidate(CGRect(x: 2000, y: 0, width: 38, height: 60), onScreen: true))
    }

    @Test func dualDisplayMirrorsCannotBlockHidingOnThePrimaryBar() {
        let bar = CGRect(x: 1341, y: 0, width: 36, height: 24)
        let icon = CGRect(x: 1377, y: 0, width: 38, height: 24)
        let mirror = CGRect(x: -1181, y: 0, width: 38, height: 60)
        let closed = CGRect(x: -3402, y: 0, width: 5016, height: 24)
        let hidden = CGRect(x: -3440, y: 0, width: 38, height: 24)
        func accepts(_ frame: CGRect, _ divider: CGRect, named: Bool = true) -> Bool {
            MenuBarRetryPolicy.belongsToBar(frame, divider: divider, primaryWidth: 2560, hasName: named)
        }
        #expect(accepts(icon, bar))
        #expect(!accepts(mirror, bar, named: false))
        #expect(!accepts(mirror, closed, named: false))
        #expect(!accepts(mirror.offsetBy(dx: 2560, dy: 0), bar, named: false))
        #expect(!accepts(icon.offsetBy(dx: -2560, dy: 0), bar, named: false))
        #expect(!accepts(icon.offsetBy(dx: -2560, dy: 0), closed, named: false))
        #expect(!accepts(icon.offsetBy(dx: 2560, dy: 0), closed, named: false))
        #expect(accepts(hidden, closed))
        #expect(accepts(hidden, closed, named: false))
        let parked = bar.offsetBy(dx: 0, dy: -68)
        #expect(!MenuBarRetryPolicy.isActiveBar(parked))
        #expect(accepts(icon.offsetBy(dx: 0, dy: -68), parked))
        #expect(!accepts(mirror, parked, named: false))
        #expect(accepts(hidden, closed.offsetBy(dx: 0, dy: -68)))
        #expect(MenuBarRetryPolicy.isActiveBar(closed))
    }

    @Test func oversizedStatusWindowCannotMoveClicksOrShieldsBelowMenuBar() {
        let window = CGRect(x: 1200, y: 0, width: 38, height: 60)
        let target = MenuBarRetryPolicy.interactionFrame(window, menuBarHeight: 22)
        #expect(target.midY == 11)
        #expect(target.height == 22)
        #expect(target.width == window.width)
        #expect(target.maxY <= 22)
        #expect(MenuBarRetryPolicy.interactionFrame(window, menuBarHeight: 32).midY == 16)
    }

    @Test func correctlyPartitionedSectionsCanHideWhileInternalOrderNeedsRepair() {
        let entries = [entry("a", 250, .hidden), entry("b", 200, .hidden), entry("v", 350, .visible)]
        #expect(MenuBarLayoutPolicy.canCollapse(entries, boundary: boundary))
        #expect(!MenuBarLayoutPolicy.isSynchronized(entries, boundary: boundary))
        #expect(!MenuBarLayoutPolicy.canCollapse([entry("visible", 250, .visible)], boundary: boundary))
        #expect(!MenuBarLayoutPolicy.canCollapse([entry("hidden", 350, .hidden)], boundary: boundary))
    }

}
