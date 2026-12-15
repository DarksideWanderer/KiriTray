import ApplicationServices
import Foundation
import os

struct FinderMousePolicy {
    enum Action: Equatable { case pass, consume, open }
    var enabled = false
    var finderFrontmost = false
    var modifierMenu = false
    var middleClick = false
    var modifier: CGEventFlags = .maskShift
    var busy = false
    private var pendingButton: Int64?

    mutating func handle(type: CGEventType, flags: CGEventFlags, button: Int64, tagged: Bool) -> Action {
        guard !tagged else { return .pass }
        if (type == .rightMouseUp || type == .otherMouseUp), pendingButton == button {
            pendingButton = nil; return .consume
        }
        guard enabled, finderFrontmost, !busy, pendingButton == nil else { return .pass }
        let matches = modifierMenu && type == .rightMouseDown && flags.contains(modifier)
            || middleClick && type == .otherMouseDown && button == 2
        guard matches else { return .pass }
        pendingButton = button
        return .open
    }
}

/// The only mutable event tap is mouse-only and lives on its own run loop.
/// The callback reads a small locked snapshot and queues UI work; it never calls
/// AppKit/AX/WindowServer, waits for the main thread, or re-posts input.
final class FinderMouseMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "TAIO.Finder.mouse-input", qos: .userInteractive)
    private let logger = Logger(subsystem: "com.darkside.TAIO", category: "input-health")
    private var policy = FinderMousePolicy()
    private var generation = 0
    private var running = false
    private var runLoop: CFRunLoop?
    private var tap: CFMachPort?
    private let onOpen: @Sendable (CGPoint) -> Void
    private let onStatus: @Sendable (String) -> Void

    init(onOpen: @escaping @Sendable (CGPoint) -> Void, onStatus: @escaping @Sendable (String) -> Void) {
        self.onOpen = onOpen; self.onStatus = onStatus
    }
    func configure(enabled: Bool, finderFrontmost: Bool, modifierMenu: Bool,
                   middleClick: Bool, modifier: CGEventFlags, busy: Bool) {
        lock.lock(); defer { lock.unlock() }
        policy.enabled = enabled; policy.finderFrontmost = finderFrontmost
        policy.modifierMenu = modifierMenu; policy.middleClick = middleClick
        policy.modifier = modifier; policy.busy = busy
    }
    func start() {
        lock.lock()
        guard !running else { lock.unlock(); return }
        running = true; generation += 1; let expected = generation
        lock.unlock()
        queue.async { [self] in run(expected: expected) }
    }
    func stop() {
        lock.lock()
        generation += 1; running = false
        policy = FinderMousePolicy()
        let loop = runLoop; let port = tap
        runLoop = nil; tap = nil
        lock.unlock()
        if let port { CGEvent.tapEnable(tap: port, enable: false) }
        if let loop {
            CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { CFRunLoopStop(loop) }
            CFRunLoopWakeUp(loop)
        }
    }
    private func run(expected: Int) {
        let callback: CGEventTapCallBack = { _, type, event, pointer in
            guard let pointer else { return Unmanaged.passUnretained(event) }
            return Unmanaged<FinderMouseMonitor>.fromOpaque(pointer).takeUnretainedValue().handle(type, event)
        }
        let mask = [CGEventType.rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp]
            .reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            lock.lock(); let current = generation == expected; if current { running = false }; lock.unlock()
            if current { onStatus(L10n.tr("grant.accessibility.and.input.monitoring.then.toggle.the")) }
            return
        }
        let loop = CFRunLoopGetCurrent()!
        lock.lock()
        guard running, generation == expected else { lock.unlock(); CFMachPortInvalidate(port); return }
        tap = port; runLoop = loop
        lock.unlock()
        CFRunLoopAddSource(loop, source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        onStatus(L10n.tr("fallback.menu.ready"))
        logger.info("Mouse-only event tap started on dedicated run loop")
        CFRunLoopRun()
        CGEvent.tapEnable(tap: port, enable: false)
        CFRunLoopRemoveSource(loop, source, .commonModes); CFMachPortInvalidate(port)
        lock.lock()
        if generation == expected { running = false; tap = nil; runLoop = nil }
        lock.unlock()
    }
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // Fail closed. In particular, do not immediately re-enable a tap
            // that WindowServer has disabled while the UI is overloaded.
            logger.error("Mouse event tap disabled by system: \(type.rawValue)")
            onStatus(L10n.tr("fallback.paused.by.macos.toggle.to.retry.finder"))
            CFRunLoopStop(CFRunLoopGetCurrent())
            return Unmanaged.passUnretained(event)
        }
        lock.lock()
        let action = policy.handle(type: type, flags: event.flags,
                                   button: event.getIntegerValueField(.mouseEventButtonNumber),
                                   tagged: event.getIntegerValueField(.eventSourceUserData) == MenuBarInteraction.eventTag)
        lock.unlock()
        if action == .open { onOpen(event.location) }
        return action == .pass ? Unmanaged.passUnretained(event) : nil
    }
}
