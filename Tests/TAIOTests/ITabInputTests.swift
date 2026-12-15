import AppKit
import Testing
@testable import TAIO

struct ITabInputTests {
    @Test @MainActor func actualMouseEventsDoNotReadKeyboardOnlyProperties() throws {
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            #expect(ITabLocalKeyAction.action(for: event, ownsFocus: true) == nil)
        }
    }
    @Test func neverConsumesKeysOutsideSwitcherFocus() {
        for code: UInt16 in [0, 9, 36, 48, 49, 53, 76, 123, 124] {
            #expect(ITabLocalKeyAction.action(keyCode: code, isKeyDown: true, ownsFocus: false, modifiers: []) == nil)
        }
    }
    @Test func ordinaryTypingAndOtherShortcutsPassThrough() {
        for code: UInt16 in [0, 9, 49, 51] {
            #expect(ITabLocalKeyAction.action(keyCode: code, isKeyDown: true, ownsFocus: true, modifiers: []) == nil)
        }
        for modifiers: NSEvent.ModifierFlags in [.command, .control, [.command, .option]] {
            #expect(ITabLocalKeyAction.action(keyCode: 36, isKeyDown: true, ownsFocus: true, modifiers: modifiers) == nil)
        }
    }
    @Test func tabAndBacktabStayInTheSwitcherWithoutDoubleStepping() {
        #expect(ITabLocalKeyAction.action(keyCode: 48, isKeyDown: true, ownsFocus: true, modifiers: []) == .next)
        #expect(ITabLocalKeyAction.action(keyCode: 48, isKeyDown: true, ownsFocus: true, modifiers: .shift) == .previous)
        for flags: NSEvent.ModifierFlags in [.option, [.option, .shift], .control, .command] {
            #expect(ITabLocalKeyAction.action(keyCode: 48, isKeyDown: true, ownsFocus: true, modifiers: flags) == nil)
        }
    }
    @Test func gridRespectsScreenAndKeepsSelectionOnPage() {
        for size in [CGSize(width: 1440, height: 880), CGSize(width: 760, height: 480)] {
            for count in 1...42 {
                let layout = ITabLayout(count: count, visible: size)
                #expect(layout.panel.width <= size.width && layout.panel.height <= size.height)
                for index in 0..<count {
                    let range = layout.indices(around: index)
                    #expect(range.contains(index) && range.count <= 12 && range.upperBound <= count)
                }
            }
        }
    }

    @Test func localNavigationWorksWhileOptionIsHeld() {
        #expect(ITabLocalKeyAction.action(keyCode: 36, isKeyDown: true, ownsFocus: true, modifiers: .option) == .commit)
        #expect(ITabLocalKeyAction.action(keyCode: 53, isKeyDown: true, ownsFocus: true, modifiers: .option) == .cancel)
        #expect(ITabLocalKeyAction.action(keyCode: 123, isKeyDown: true, ownsFocus: true, modifiers: .option) == .previous)
        #expect(ITabLocalKeyAction.action(keyCode: 124, isKeyDown: true, ownsFocus: true, modifiers: .option) == .next)
        #expect(ITabLocalKeyAction.action(keyCode: 36, isKeyDown: false, ownsFocus: true, modifiers: .option) == nil)
    }
}
