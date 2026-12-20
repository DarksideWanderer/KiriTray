import Foundation
import Testing
@testable import TAIO

struct MenuBarLayoutRegressionTests {
    typealias Policy = MenuBarLayoutPolicy
    typealias Entry = MenuBarLayoutPolicy.Entry
    private let open = CGRect(x: 1756, y: 0, width: 36, height: 60)
    private let closed = CGRect(x: -3224, y: 0, width: 5016, height: 60)

    private func item(_ id: String, _ x: CGFloat, _ width: CGFloat, _ mode: MenuBarVisibilityMode) -> Entry {
        Entry(id: id, frame: CGRect(x: x, y: 0, width: width, height: 60), mode: mode)
    }

    // Real widths and positions, in desired order, from the exposed nine-icon section.
    private var nine: [Entry] {
        [item("right",1605,38,.alwaysHidden), item("copy",1567,38,.alwaysHidden),
         item("proxy",1643,82,.alwaysHidden), item("backup",1460,38,.alwaysHidden),
         item("shot",1380,44,.alwaysHidden), item("remote",1498,35,.alwaysHidden),
         item("switch",1533,34,.alwaysHidden), item("search",1725,31,.hidden),
         item("mouse",1424,36,.hidden)]
    }

    @Test func collapsesBeforeSortingEvenWhenBothSidesAreOutOfOrder() {
        let entries = nine + [item("music",2076,38,.visible), item("dock",1792,38,.visible)]
        #expect(Policy.dividerChange(entries, boundary: open) == .collapse)
        #expect(!Policy.isSynchronized(entries, boundary: open))
        let after = nine.map { item($0.id, $0.frame.minX - 4980, $0.frame.width, $0.mode) } + Array(entries.suffix(2))
        #expect(Policy.dividerChange(Array(after), boundary: closed) == .keep)
        #expect(Policy.nextMove(Array(after), boundary: closed)?.id != "music")
    }

    @Test func groupingAndFinalScreenVisibilityAreDifferentChecks() {
        let left = [item("a", 1700, 30, .hidden)]
        #expect(Policy.canCollapse(left, boundary: open))
        #expect(!Policy.isSynchronized(left, boundary: open))
        #expect(Policy.isSynchronized([item("a", -3300, 30, .hidden)], boundary: closed))
        #expect(Policy.dividerChange([item("v", 1800, 30, .visible)], boundary: closed) == .expand)
    }

    @Test func recoversExposedRunWithoutHidingNowPlayingOrReorderingVisibleIcons() {
        let divider = CGRect(x: 1389, y: 0, width: 36, height: 24)
        let run = [item("backup",1425,38,.alwaysHidden), item("shot",1463,44,.alwaysHidden),
                   item("remote",1507,35,.alwaysHidden), item("desk",1542,34,.alwaysHidden),
                   item("agent",1576,38,.hidden)]
        let nowPlaying = CGRect(x: 1614, y: 0, width: 33, height: 24)
        let rest = [item("search",1647,31,.hidden), item("mouse",1678,36,.hidden),
                    item("input",1714,44,.visible), item("music",1970,38,.visible)]
        let entries = run + rest
        #expect(!Policy.isSynchronized(entries, boundary: divider))
        #expect(Policy.dividerInsertionTarget(entries, boundary: divider, fixed: [nowPlaying])?.x == 1612)
        let moved = divider.offsetBy(dx: 189, dy: 0)
        let left = run.map { item($0.id, $0.frame.minX - 36, $0.frame.width, $0.mode) }
        #expect(Policy.dividerChange(left + rest, boundary: moved, fixed: [nowPlaying]) == .collapse)
        let collapsed = CGRect(x: -3402, y: 0, width: 5016, height: 24)
        let hidden = left.map { item($0.id, $0.frame.minX - 4980, $0.frame.width, $0.mode) }
        let next = Policy.nextMove(hidden + rest, boundary: collapsed)
        #expect(next?.id == "mouse")
        #expect(next?.target.x == collapsed.minX - 2)
        #expect(Policy.nextMove(hidden + rest, boundary: collapsed, skipping: ["mouse"])?.id == "search")
        #expect(Policy.nextMove(hidden + rest, boundary: collapsed, skipping: ["search","mouse"]) == nil)
        #expect(!Policy.isSynchronized(hidden + rest, boundary: collapsed))
    }

    @Test func passivePlacementRepairsSevenIconsSplitByDividerWhileBrowserIsProtected() {
        let divider = CGRect(x: 1468, y: 0, width: 36, height: 24)
        func item(_ id: String, _ x: CGFloat, _ width: CGFloat, _ mode: MenuBarVisibilityMode) -> Entry {
            Entry(id: id, frame: CGRect(x: x, y: 0, width: width, height: divider.height), mode: mode)
        }
        let left = [item("backup",1386,38,.alwaysHidden), item("shot",1424,44,.alwaysHidden)]
        let right = [item("remote",1504,35,.alwaysHidden), item("desk",1539,34,.alwaysHidden),
                     item("agent",1573,38,.hidden), item("search",1611,31,.hidden), item("mouse",1642,36,.hidden)]
        let visible = [item("input",1711,44,.visible), item("music",2037,38,.visible)]
        let nowPlaying = CGRect(x: 1678, y: 0, width: 33, height: 24)
        let entries = left + right + visible
        #expect(entries.allSatisfy {
            MenuBarRetryPolicy.belongsToBar($0.frame, divider: divider, primaryWidth: 2560, hasName: true)
        })
        #expect(MenuBarPointerPolicy.deferMaintenance(frontmost: "com.google.Chrome"))
        #expect(Policy.dividerPosition(entries, boundary: divider, fixed: [nowPlaying], screenWidth: 2560) == 880)
        let activeFocus = CGRect(x: 1454, y: 0, width: 38, height: 24)
        #expect(Policy.dividerPosition(entries, boundary: divider, fixed: [activeFocus, nowPlaying], screenWidth: 2560) == nil)

        // Verify the *observed* placement before widening the divider.
        let moved = divider.offsetBy(dx: 174, dy: 0)
        let grouped = left + right.map { item($0.id, $0.frame.minX - divider.width, $0.frame.width, $0.mode) }
        #expect(Policy.dividerPosition(grouped + visible, boundary: moved, fixed: [nowPlaying], screenWidth: 2560) == nil)
        #expect(Policy.dividerChange(grouped + visible, boundary: moved, fixed: [nowPlaying]) == .collapse)
        let collapsed = CGRect(x: -3338, y: 0, width: 5016, height: 24)
        let hidden = grouped.map { item($0.id, $0.frame.minX - 4980, $0.frame.width, $0.mode) }
        #expect(Policy.isSynchronized(hidden + visible, boundary: collapsed))
        #expect(Policy.dividerChange(hidden + visible, boundary: collapsed, fixed: [nowPlaying]) == .keep)
        #expect(Policy.dividerPosition(hidden + visible, boundary: collapsed, fixed: [nowPlaying], screenWidth: 2560) == nil)
    }

    @Test func passiveReadbackAndBackoffWorkWithoutBrowserGesturesOrScreenCapture() {
        var policy = MenuBarRefreshPolicy(monitoring: true, needsCheck: true, deferredForBrowser: true)
        for delay in [0.18, 0.12, MenuBarRetryPolicy.delay(failures: 1), MenuBarRetryPolicy.delay(failures: 2)] {
            policy.pendingDelay = delay
            #expect(policy.interval == delay)
            #expect(policy.icons == .none)
        }
        policy.pendingDelay = nil
        #expect(policy.interval == 30)
        policy.suspended = true
        policy.pendingDelay = 0.18
        #expect(policy.interval == nil)
    }

    @Test func passivePlacementCannotCrossUnknownVisibleOrFixedItems() {
        let first = item("first",1792,32,.hidden)
        let second = item("second",1824,32,.alwaysHidden)
        let visible = item("visible",1824,32,.visible)
        let last = item("last",1856,32,.hidden)
        func position(_ entries: [Entry], fixed: [CGRect] = []) -> CGFloat? {
            Policy.dividerPosition(entries, boundary: open, fixed: fixed, screenWidth: 2560)
        }
        #expect(position([second]) == nil)
        #expect(position([first, last]) == 734)
        #expect(position([last, first, visible]) == 734)
        #expect(position([first, second], fixed: [second.frame]) == 734)
        #expect(position([first, second], fixed: [first.frame]) == nil)
        #expect(position([item("left",1710,46,.visible), first]) == nil)
        #expect(position([first], fixed: [CGRect(x: 1700, y: 0, width: 42, height: 60)]) == nil)
        #expect(Policy.dividerPosition([first], boundary: closed, fixed: [], screenWidth: 2560) == 734)
    }

    @Test func dividerCannotSweepPastUnidentifiedOrVisibleWindows() {
        let a = item("a",1792,30,.alwaysHidden)
        let b = item("b",1822,30,.hidden)
        let v = item("v",1852,30,.visible)
        #expect(Policy.dividerInsertionTarget([b,a,v], boundary: open, fixed: [])?.x == 1850)
        #expect(Policy.dividerInsertionTarget([a,v], boundary: open, fixed: []) == nil)
        #expect(Policy.dividerInsertionTarget([a,b,v], boundary: open, fixed: [b.frame]) == nil)
        #expect(Policy.dividerInsertionTarget([a,item("b",1840,30,.hidden)], boundary: open, fixed: []) == nil)
        #expect(Policy.dividerInsertionTarget([a,b,v], boundary: closed, fixed: []) == nil)
        #expect(Policy.dividerChange(nine, boundary: open, fixed: [item("fixed",1300,30,.visible).frame]) == .keep)
        #expect(Policy.dividerChange(nine, boundary: open, fixed: [item("inactive",-3521,38,.visible).frame]) == .collapse)
    }

    @Test func wronglyPlacedVisibleItemBlocksCollapse() {
        let entries = nine + [item("visible", 1340, 40, .visible)]
        #expect(Policy.dividerChange(entries, boundary: open) == .keep)
        #expect(Policy.nextMove(entries, boundary: open)?.id == "visible")
    }

    @Test func temporaryShowNeverRevealsNeighbours() {
        let entries = [item("stays", -3400, 30, .alwaysHidden), item("opened", 1810, 40, .hidden)]
        #expect(Policy.dividerChange(entries, boundary: closed) == .keep)
        #expect(Policy.nextMove(entries, boundary: closed)?.id == "opened")
        #expect(Policy.dividerChange(nine + [item("opened", 1810, 40, .hidden)], boundary: open) == .collapse)
    }

    @Test func insertsInDescendingPriorityAtTheLeftEdge() {
        let entries = [item("a", 1820, 30, .visible), item("b", 1850, 30, .visible),
                       item("c", 1880, 30, .visible), item("d", 1792, 28, .visible)]
        let move = Policy.nextMove(entries, boundary: open)
        #expect(move?.id == "c")
        #expect((move?.target.x ?? 9999) <= 1794)
        let after = [item("a", 1850, 30, .visible), item("b", 1880, 30, .visible),
                     item("c", 1792, 28, .visible), item("d", 1820, 30, .visible)]
        #expect(Policy.nextMove(after, boundary: open)?.id == "b")
        #expect(Policy.nextMove(after, boundary: open)?.target.x == move?.target.x)
    }

    @Test func descendingPriorityInsertionDoesNotCrossTheHiddenDivider() {
        let entries = [item("a", -3350, 36, .alwaysHidden), item("b", -3255, 31, .hidden),
                       item("c", -3314, 59, .hidden), item("v", 1792, 38, .visible)]
        let move = Policy.nextMove(entries, boundary: closed)
        #expect(move?.id == "b")
        #expect((move?.target.x ?? 0) < -3350)
        let visible = [item("a", 1830, 38, .visible), item("b", 1792, 38, .visible)]
        #expect(Policy.nextMove(visible, boundary: closed)?.target.x == 1790)
        #expect(Policy.editedItemMove("a", entries: visible, boundary: closed)?.target.x == 1790)
        let crossing = [item("a", -3300, 38, .visible), item("b", 1792, 38, .visible)]
        #expect((Policy.nextMove(crossing, boundary: closed)?.target.x ?? 0) > closed.maxX)
    }

    @Test func replaysOriginalNineWithoutDraggingAnItemTwice() throws {
        let desired = nine
        var physical = desired.sorted { $0.frame.minX < $1.frame.minX }
        var moves = [String]()
        for _ in 0...desired.count {
            var x = closed.minX - physical.reduce(0) { $0 + $1.frame.width }
            var frames = [String: Entry]()
            for icon in physical {
                frames[icon.id] = item(icon.id, x, icon.frame.width, icon.mode)
                x += icon.frame.width
            }
            let entries = desired.compactMap { frames[$0.id] }
            guard let move = Policy.nextMove(entries, boundary: closed) else {
                #expect(Policy.isSynchronized(entries, boundary: closed))
                break
            }
            let left = try #require(physical.first.flatMap { frames[$0.id] })
            #expect(move.target.x < left.frame.minX)
            let index = try #require(physical.firstIndex { $0.id == move.id })
            let icon = physical.remove(at: index)
            physical.insert(icon, at: 0)
            moves.append(icon.id)
        }
        #expect(moves == Array(desired.dropLast().reversed().map(\.id)))
        #expect(physical.map(\.id) == desired.map(\.id))
    }

    @Test func stableGroupingPreservesOfflineRulesAndUnknownItems() {
        let ids = (0..<1146).map { "history-\($0)" }
        var modes: [String: MenuBarVisibilityMode] = [:]
        for (i, id) in ids.enumerated() {
            if i.isMultiple(of: 7) { modes[id] = .alwaysHidden }
            else if i.isMultiple(of: 5) { modes[id] = .hidden }
            else if i.isMultiple(of: 3) { modes[id] = .visible }
        }
        let expected = [MenuBarVisibilityMode.alwaysHidden, .hidden, .visible].flatMap { mode in
            ids.filter { (modes[$0] ?? .visible) == mode }
        }
        #expect(Policy.ordered(ids, modes: modes) == expected)
        #expect(Policy.ordered(expected, modes: modes) == expected)
    }

    @Test func allFiveItemPermutationsConvergeInAtMostFourMoves() {
        let target = Array(0..<5)
        func verify(_ actual: [Int]) {
            if actual.count < target.count {
                for id in target where !actual.contains(id) { verify(actual + [id]) }
                return
            }
            var physical = actual
            var moves = 0
            for _ in 0..<4 {
                let entries = target.map { id in
                    item(String(id), CGFloat(1800 + 30 * physical.firstIndex(of: id)!), 30, .visible)
                }
                guard let move = Policy.nextMove(entries, boundary: open), let id = Int(move.id) else { break }
                let left = Set(entries.filter { $0.frame.midX < move.target.x }.compactMap { Int($0.id) })
                physical.removeAll { $0 == id }
                let insertion = physical.prefix { left.contains($0) }.count
                physical.insert(id, at: insertion)
                moves += 1
            }
            #expect(physical == target, "Original order \(actual)")
            // With left insertion only the longest ordered suffix can stay.
            let minimum = (1..<target.count).last { actual.firstIndex(of: $0 - 1)! > actual.firstIndex(of: $0)! } ?? 0
            #expect(moves == minimum, "Original order \(actual)")
        }
        verify([])
    }
}

extension MenuBarLayoutRegressionTests {
    @Test func emptyWindowIDCannotReadAnotherWindow() {
        #expect(MenuBarWindowQuery.frame(for: 0, owner: 1) == nil)
    }

    @Test func pendingReadbackUsesShortDeadlineAndKeepsFailureBackoff() {
        var policy = MenuBarRefreshPolicy(monitoring: true, needsCheck: true, pendingDelay: 0.25)
        #expect(policy.interval == 0.25)
        policy.retryAfter = 15
        #expect(policy.interval == 15)
        policy.monitoring = false
        #expect(policy.interval == nil)
        policy.requested = true
        policy.retryAfter = 0
        #expect(policy.interval == 0.25)
        policy.suspended = true
        #expect(policy.interval == nil)
    }

    @Test func remainingIdleDelayUsesTheMostRecentSource() {
        let tracker = MenuBarInteraction(clock: { 1 }, keyboardState: { MenuBarKeyboardState(idleSeconds: 0.8) })
        #expect(tracker.remainingIdleDelay == 1.2)
        #expect(!tracker.isIdle)
    }
}
