import Carbon
import Testing
@testable import TAIO

struct ClipboardHotkeyTests {
    private func event(kind: UInt32 = UInt32(kEventHotKeyPressed), identifier: EventHotKeyID?) throws -> EventRef {
        var reference: EventRef?
        try #require(CreateEvent(nil, OSType(kEventClassKeyboard), kind, 0, 0, &reference) == noErr)
        let event = try #require(reference)
        if var identifier {
            let result = SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           MemoryLayout<EventHotKeyID>.size, &identifier)
            if result != noErr { ReleaseEvent(event); throw TestEventError.parameter }
        }
        return event
    }
    private enum TestEventError: Error { case parameter }

    @Test func clipboardHotkeyDoesNotConsumeOtherModulesShortcuts() throws {
        let own = try event(identifier: .init(signature: ClipboardHotkeyEvent.signature, id: ClipboardHotkeyEvent.id))
        defer { ReleaseEvent(own) }
        #expect(ClipboardHotkeyEvent.matches(own))
        for identifier in [EventHotKeyID(signature: 0x5441494F, id: 1), // capture
                           EventHotKeyID(signature: 0x54495442, id: 1), // iTab
                           EventHotKeyID(signature: 0x49424152, id: 1), // iBar
                           EventHotKeyID(signature: ClipboardHotkeyEvent.signature, id: 2)] {
            let other = try event(identifier: identifier)
            defer { ReleaseEvent(other) }
            #expect(!ClipboardHotkeyEvent.matches(other))
        }
    }

    @Test func ordinaryKeysAndMissingHotkeyPayloadAreNotHandled() throws {
        let missing = try event(identifier: nil)
        defer { ReleaseEvent(missing) }
        #expect(!ClipboardHotkeyEvent.matches(missing))
        let ordinary = try event(kind: UInt32(kEventRawKeyDown), identifier: .init(signature: ClipboardHotkeyEvent.signature, id: ClipboardHotkeyEvent.id))
        defer { ReleaseEvent(ordinary) }
        #expect(!ClipboardHotkeyEvent.matches(ordinary))
    }
}
