import AppKit

/// iBar owns a mouse-only source. It must not construct keyboard events or alter
/// the shared HID source's flags, filtering, or suppression settings.
enum MenuBarMouseEvents {
    static func source() -> CGEventSource? {
        let privateSource = CGEventSource(stateID: .privateState)
        privateSource?.localEventsSuppressionInterval = 0
        return privateSource
    }

    static func make(_ type: CGEventType, at point: CGPoint, source: CGEventSource,
                     windowID: CGWindowID?, pid: pid_t, command: Bool = true) -> CGEvent? {
        guard [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(type),
              // A private source reports its allocated table ID, not the -1
              // creation sentinel. Reject both shared state tables explicitly.
              source.sourceStateID != .hidSystemState,
              source.sourceStateID != .combinedSessionState,
              let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else { return nil }
        event.flags = command ? .maskCommand : []
        event.setIntegerValueField(.eventSourceUserData, value: MenuBarInteraction.eventTag)
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid))
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.setIntegerValueField(.mouseEventNumber, value: 1)
        if let windowID {
            if let field = CGEventField(rawValue: 51) { event.setIntegerValueField(field, value: Int64(windowID)) }
            event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(windowID))
            event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(windowID))
        }
        return event
    }
}

/// Read accumulated activity, never register a keyboard listener or read keys.
struct MenuBarKeyboardState: Sendable {
    var down: UInt32 = 0
    var up: UInt32 = 0
    var modifiers: UInt32 = 0
    var flags: CGEventFlags = []
    var idleSeconds: TimeInterval = .greatestFiniteMagnitude

    static func current() -> Self {
        // Hardware state keeps iBar's private command-mouse source out of the
        // physical modifier check. Session counters also catch virtual input.
        Self(down: CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown),
             up: CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyUp),
             modifiers: CGEventSource.counterForEventType(.combinedSessionState, eventType: .flagsChanged),
             flags: CGEventSource.flagsState(.hidSystemState),
             idleSeconds: [CGEventType.keyDown, .keyUp, .flagsChanged].map {
                 CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
             }.min() ?? 0)
    }
}

/// Events emitted by TAIO must not be mistaken for fresh user input. iBar's
/// NSEvent monitors are strictly mouse-only, including inside its own app.
final class MenuBarInteraction: @unchecked Sendable {
    static let shared = MenuBarInteraction()
    static let eventTag: Int64 = 0x5441494F49424152
    static let mouseEvents: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel]

    /// A Command-release near the status items is only a hint. Re-read the
    /// saved order and actual geometry before considering a correction.
    static func suggestsLayoutChange(_ event: NSEvent, divider: CGRect?) -> Bool {
        guard event.type == .leftMouseUp, event.modifierFlags.contains(.command),
              let divider, !divider.isEmpty, let mouse = event.cgEvent,
              mouse.getIntegerValueField(.eventSourceUserData) != eventTag else { return false }
        let point = mouse.location
        return point.y >= divider.minY && point.y < divider.maxY && point.x >= max(0, divider.minX)
    }

    private let lock = NSLock()
    private let clock: @Sendable () -> TimeInterval
    private let keyboardState: @Sendable () -> MenuBarKeyboardState
    private let initialKeyboard: MenuBarKeyboardState
    private var lastInput: TimeInterval
    private var counter: UInt64 = 0
    private var travel = CGPoint.zero
    init(clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         keyboardState: @escaping @Sendable () -> MenuBarKeyboardState = { MenuBarKeyboardState.current() }) {
        self.clock = clock; self.keyboardState = keyboardState
        initialKeyboard = keyboardState(); lastInput = clock()
    }

    func beginObservation() {
        lock.lock()
        // Input while disarmed is unknown. Require a fresh idle interval.
        lastInput = clock()
        lock.unlock()
    }

    func observe(_ event: NSEvent) {
        guard !Self.mouseEvents.intersection(NSEvent.EventTypeMask(rawValue: 1 << event.type.rawValue)).isEmpty else { return }
        guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != Self.eventTag else { return }
        lock.lock()
        lastInput = clock()
        counter &+= 1
        if [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged].contains(event.type), let cg = event.cgEvent {
            travel.x += CGFloat(cg.getIntegerValueField(.mouseEventDeltaX))
            travel.y += CGFloat(cg.getIntegerValueField(.mouseEventDeltaY))
        }
        lock.unlock()
    }
    var modifierFlags: CGEventFlags {
        keyboardState().flags
    }
    var pointerTravel: CGPoint {
        lock.lock(); defer { lock.unlock() }
        return travel
    }
    var revision: UInt64 {
        let keyboard = keyboardState()
        lock.lock(); defer { lock.unlock() }
        // Compare activity, not down/up balance (the OS does not promise that
        // those counts balance). Wrapping subtraction handles UInt32 rollover.
        return counter &+ UInt64(keyboard.down &- initialKeyboard.down)
            &+ UInt64(keyboard.up &- initialKeyboard.up)
            &+ UInt64(keyboard.modifiers &- initialKeyboard.modifiers)
    }
    var remainingIdleDelay: TimeInterval {
        let keyboardIdle = keyboardState().idleSeconds
        guard keyboardIdle.isFinite else { return 1.2 }
        lock.lock(); defer { lock.unlock() }
        let idle = max(0, min(clock() - lastInput, keyboardIdle))
        return max(0, 1.2 - idle)
    }

    var isIdle: Bool { remainingIdleDelay == 0 }
}

enum MenuBarRetryPolicy {
    static func isActiveBar(_ frame: CGRect) -> Bool {
        !frame.isEmpty && abs(frame.minY) <= 8
    }

    /// On a second display WindowServer can publish *unnamed* copies at
    /// y = 0 even if that display has a different origin. When the primary
    /// bar is parked above a full-screen Space, follow its real row for
    /// inventory only. Negative x by itself is not proof of a hidden icon.
    static func belongsToBar(_ frame: CGRect, divider: CGRect?, primaryWidth: CGFloat, hasName: Bool) -> Bool {
        if let divider {
            guard abs(frame.height - divider.height) <= 2 else { return false }
            // Already hidden originals can stay at the normal y while the
            // visible part of the menu bar slides away.
            let parkedHidden = divider.minX < 0 && frame.maxX <= divider.minX + 1 && isActiveBar(frame)
            guard abs(frame.minY - divider.minY) <= 2 || parkedHidden else { return false }
        } else if !isActiveBar(frame) { return false }
        if frame.minX >= primaryWidth { return false }
        if frame.maxX <= 0 && !hasName {
            guard let divider, divider.minX < 0, frame.maxX <= divider.minX + 1 else { return false }
        }
        return true
    }

    static func isPopupMenu(layer: Int) -> Bool {
        // Display utilities keep overlay windows above the popup layer for
        // their entire lifetime. They must not suspend icon restoration.
        layer == Int(CGWindowLevelForKey(.popUpMenuWindow))
    }

    static func interactionFrame(_ frame: CGRect, menuBarHeight: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: frame.minY, width: frame.width,
               height: min(frame.height, max(1, menuBarHeight)))
    }

    static func isLayoutCandidate(_ frame: CGRect, onScreen: Bool, hasName: Bool = false) -> Bool {
        // WindowServer retains auxiliary/offscreen windows at (0,0).
        // Real collapsed status items remain at negative x and must stay tracked.
        if !onScreen && frame.origin == .zero { return false }
        return onScreen || hasName || frame.maxX <= 0
    }

    /// Never apply a planned gesture after WindowServer has shifted its source.
    static func matchesSource(_ frame: CGRect, expectedCenter: CGPoint) -> Bool {
        !frame.isEmpty && frame.midX.isFinite && frame.midY.isFinite &&
        abs(frame.midX - expectedCenter.x) <= 2 && abs(frame.midY - expectedCenter.y) <= 2
    }

    static func delay(failures: Int) -> TimeInterval {
        let delays: [TimeInterval] = [5, 15, 30, 60, 120, 300]
        return delays[min(max(failures - 1, 0), delays.count - 1)]
    }
}

/// Browser players can hide their controls while the pointer is still. An
/// application switch, toolbar hover or elapsed idle delay is not user consent
/// to drag a status item over a browser. Defer even a queued restore.
enum MenuBarPointerPolicy {
    static func deferMaintenance(frontmost: String?) -> Bool {
        guard let id = frontmost, !id.isEmpty else { return true }
        return id == "com.google.Chrome" || id.hasPrefix("com.google.Chrome.")
            || ["com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.microsoft.edgemac",
                "org.mozilla.firefox", "com.brave.Browser", "company.thebrowser.Browser",
                "org.chromium.Chromium", "com.vivaldi.Vivaldi", "com.operasoftware.Opera"].contains(id)
    }

    static func restoration(origin: CGPoint, delta: CGPoint, current: CGPoint?) -> CGPoint? {
        let target = CGPoint(x: origin.x + delta.x, y: origin.y + delta.y)
        return current == target ? nil : target
    }
}
