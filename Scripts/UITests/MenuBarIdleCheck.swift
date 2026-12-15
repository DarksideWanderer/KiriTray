import Foundation
import Darwin

/// Isolate production timer behavior from installed apps, AX, WindowServer,
/// permissions and input hooks. Only the number of scheduled passes is measured.
@main struct MenuBarIdleCheck {
    @MainActor static func main() {
        let scheduler = MenuBarRefreshScheduler()
        var passes = 0
        var captures = 0
        var policy = MenuBarRefreshPolicy(monitoring: true)
        func schedule() {
            scheduler.schedule(policy) {
                passes += 1
                if policy.icons != .none { captures += 1 }
                schedule()
            }
        }
        schedule()
        RunLoop.main.run(until: .now.addingTimeInterval(35))
        print("stable_seconds=35 callbacks=\(passes) captures_requested=\(captures)")
        precondition(passes == 1 && captures == 0)
        policy.needsCheck = true
        for _ in 0..<100 {
            scheduler.schedule(policy, earlierOnly: true) {
                passes += 1
                policy.needsCheck = false
                schedule()
            }
        }
        RunLoop.main.run(until: .now.addingTimeInterval(2))
        print("events=100 additional_callbacks=\(passes - 1)")
        precondition(passes == 2)
        policy.monitoring = false
        schedule()
        precondition(scheduler.next == nil)
        print("paused_timer_armed=false")
    }
}
