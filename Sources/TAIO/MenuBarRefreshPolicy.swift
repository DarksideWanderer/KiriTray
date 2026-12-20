import Foundation

/// The layout and the images have different consumers. A geometry check never
/// implies permission to take a screenshot.
struct MenuBarRefreshPolicy {
    enum Icons { case none, hidden, all }

    var monitoring: Bool
    var inspector = false
    var panel = false
    var suspended = false
    var requested = false
    var needsCheck = false
    var deferredForBrowser = false
    var retryAfter: TimeInterval = 0
    var pendingDelay: TimeInterval?

    var icons: Icons {
        guard !suspended else { return .none }
        if inspector { return .all }
        return panel ? .hidden : .none
    }

    var interval: TimeInterval? {
        guard !suspended else { return nil }
        if panel { return 2 }
        var delay: TimeInterval? = inspector ? 5 : nil
        // Browser protection suspends gestures. A Space change or a passive
        // divider repair can still request one geometry check without mouse tracking.
        if deferredForBrowser {
            return monitoring ? min(delay ?? 30, 30, pendingDelay ?? 30) : delay
        }
        if monitoring || requested {
            let maintenance = requested || needsCheck ? max(pendingDelay ?? 1, retryAfter) : 30
            delay = min(maintenance, delay ?? maintenance)
        }
        return delay
    }
}

/// Require two matching observations before correcting a layout automatically.
/// A single transient frame during screen/Space changes cannot initiate a drag.
struct MenuBarDrift {
    private var previous: [String]?

    mutating func confirm(_ signature: [String]?) -> Bool {
        defer { previous = signature }
        return signature != nil && previous == signature
    }

    mutating func reset() { previous = nil }
}

/// Own a single pending wake-up. The callback chooses the next delay after
/// reading the current state, including any changes during the last pass.
@MainActor
final class MenuBarRefreshScheduler {
    private var timer: Timer?
    var next: Date? { timer?.fireDate }

    func schedule(_ policy: MenuBarRefreshPolicy, earlierOnly: Bool = false, run: @escaping @MainActor () -> Void) {
        guard let delay = policy.interval else { cancel(); return }
        if earlierOnly, let next, next.timeIntervalSinceNow <= delay { return }
        cancel()
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.timer = nil
                run()
            }
        }
        timer?.tolerance = delay * 0.1
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
    }

    deinit { timer?.invalidate() }
}
