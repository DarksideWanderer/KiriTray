import Testing
@testable import TAIO

struct ITabPolicyTests {
    let a = ITabCandidate(id: "a", pid: 1, app: "Alpha", title: "First", onDesktop: true)
    let b = ITabCandidate(id: "b", pid: 2, app: "Beta", title: "Second", onDesktop: true)
    let c = ITabCandidate(id: "c", pid: 1, app: "Alpha", title: "Other desktop", onDesktop: false)
    func order(_ items: [ITabCandidate], current: String? = "a", desktop: Bool = true, apps: Bool = false, recent: Bool = true, history: [String] = []) -> [String] {
        ITabPolicy.ordered(items, currentID: current, currentPID: 1, currentDesktop: desktop,
                           byApplication: apps, recentFirst: recent, history: history).map(\.id)
    }
    @Test func desktopFilterPrecedesApplicationGrouping() {
        #expect(order([a,b,c], apps: true, history: ["c","b","a"]) == ["a","b"])
        #expect(order([a,b,c], desktop: false, history: ["c","b"]) == ["a","c","b"])
    }
    @Test func appModeHasExactlyOneCandidatePerPID() {
        #expect(order([c,b,a], desktop: false, apps: true) == ["a","b"])
        #expect(order([a,b,c], desktop: false, apps: false).count == 3)
    }
    @Test func recentSwitchReturnsToWindowJustLeft() {
        let history = ITabPolicy.record("b", in: ITabPolicy.record("a", in: ["c","b","a"]))
        #expect(history == ["b","a","c"])
        #expect(order([a,b,c], current: "b", desktop: false, history: history) == ["b","a","c"])
    }
    @Test func alphabeticalModeIgnoresHistoryButKeepsCurrentAtStart() {
        #expect(order([c,b,a], current: "b", desktop: false, recent: false, history: ["c","a"]) == ["b","a","c"])
    }
    @Test func reverseAndRepeatedStepsWrapSafely() {
        #expect(ITabPolicy.next(0, delta: -1, count: 3) == 2)
        #expect(ITabPolicy.next(2, delta: 1, count: 3) == 0)
        #expect(ITabPolicy.next(0, delta: -8, count: 3) == 1)
        #expect(ITabPolicy.next(0, delta: -1, count: 0) == 0)
        #expect(ITabPolicy.next(0, delta: 1, count: 1) == 0)
    }
    @Test func staleHistoryAndMissingCurrentDoNotInventCandidates() {
        #expect(order([b], current: "gone", history: ["gone","b","b"]) == ["b"])
        #expect(order([c], desktop: true).isEmpty)
    }
}
