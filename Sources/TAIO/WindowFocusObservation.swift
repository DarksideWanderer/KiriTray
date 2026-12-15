import AppKit
import ApplicationServices

/// Listen only to the current app. Registration runs on the iTab AX queue;
/// callbacks arrive on the main run loop and schedule a coalesced refresh.
final class WindowFocusObservation: @unchecked Sendable {
    let pid: pid_t
    private let observer: AXObserver
    private let notify: (Bool) -> Void

    init?(pid: pid_t, notify: @escaping (Bool) -> Void) {
        var handle: AXObserver?
        guard pid != getpid(),
              AXObserverCreate(pid, { _, _, name, context in
                  guard let context else { return }
                  let target = Unmanaged<WindowFocusObservation>.fromOpaque(context).takeUnretainedValue()
                  target.notify(name as String != kAXFocusedWindowChangedNotification)
              }, &handle) == .success, let handle else { return nil }
        self.pid = pid
        self.observer = handle
        self.notify = notify
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        let ref = Unmanaged.passUnretained(self).toOpaque()
        guard AXObserverAddNotification(handle, app, kAXFocusedWindowChangedNotification as CFString, ref) == .success else { return nil }
        for key in [kAXWindowCreatedNotification, kAXUIElementDestroyedNotification] {
            AXObserverAddNotification(handle, app, key as CFString, ref)
        }
    }

    func attach() { CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
    deinit { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
}
