import AppKit

/// Only the switcher's own key window may consume navigation keys.
enum ITabLocalKeyAction: Equatable {
    case cancel, commit, previous, next
    static func action(for event: NSEvent, ownsFocus: Bool) -> Self? {
        // Reading keyCode on a mouse event raises an Objective-C exception.
        guard event.type == .keyDown else { return nil }
        return action(keyCode: event.keyCode, isKeyDown: true, ownsFocus: ownsFocus, modifiers: event.modifierFlags)
    }
    static func action(keyCode: UInt16, isKeyDown: Bool, ownsFocus: Bool, modifiers: NSEvent.ModifierFlags) -> Self? {
        guard isKeyDown, ownsFocus, modifiers.intersection([.command, .control]).isEmpty else { return nil }
        switch keyCode {
        case 48:
            // Option combinations already arrive via registered Carbon hotkeys.
            guard !modifiers.contains(.option) else { return nil }
            return modifiers.contains(.shift) ? .previous : .next
        case 53: return .cancel
        case 36, 76: return .commit
        case 123: return .previous
        case 124: return .next
        default: return nil
        }
    }
}
