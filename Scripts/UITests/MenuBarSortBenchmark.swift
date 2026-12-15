// Deterministic replay without starting TAIO or sending events to macOS.
// Compile together with MenuBarLayoutPolicy.swift using swiftc -O.
import CoreGraphics
import Foundation

@main
enum MenuBarSortBenchmark {
    typealias Policy = MenuBarLayoutPolicy
    typealias Modes = [String: MenuBarVisibilityMode]

    // Reference implementation used before stable grouping.
    static func comparisonSort(_ ids: [String], _ modes: Modes) -> [String] {
        func rank(_ id: String) -> Int {
            switch modes[id] ?? .visible {
            case .alwaysHidden: return 0
            case .hidden: return 1
            case .visible: return 2
            }
        }
        return ids.enumerated().sorted {
            rank($0.element) == rank($1.element) ? $0.offset < $1.offset : rank($0.element) < rank($1.element)
        }.map(\.element)
    }

    static func replay(legacy: Bool) -> Int {
        // Indices refer to the configured order. Simulate the original
        // physical order with the measured widths after collapsing.
        let widths = [38, 38, 82, 38, 44, 35, 34, 31, 36]
        var order = [4, 8, 3, 5, 6, 1, 0, 2, 7]
        let divider = CGRect(x: -3224, y: 0, width: 5016, height: 60)
        for moves in 0...64 {
            if order == Array(widths.indices) { return moves }
            var x = divider.minX - CGFloat(widths.reduce(0, +))
            var frames = Array(repeating: CGRect.zero, count: widths.count)
            for i in order {
                frames[i] = CGRect(x: x, y: 0, width: CGFloat(widths[i]), height: 60)
                x = frames[i].maxX
            }
            let entries = widths.indices.map {
                Policy.Entry(id: String($0), frame: frames[$0], mode: $0 < 7 ? .alwaysHidden : .hidden)
            }
            let id: Int
            let target: CGFloat
            if legacy {
                id = widths.indices.dropLast().first { frames[$0].midX > frames[$0 + 1].midX }!
                target = frames[id + 1].minX - 2
            } else {
                guard let move = Policy.nextMove(entries, boundary: divider),
                      let index = Int(move.id) else { fatalError("Unresolved order") }
                id = index
                target = move.target.x
            }
            order.removeAll { $0 == id }
            let position = order.prefix { frames[$0].midX < target }.count
            order.insert(id, at: position)
        }
        fatalError("Move limit reached")
    }

    static func main() {
        print("nine-item replay moves: previous=\(replay(legacy: true)) current=\(replay(legacy: false))")
        let ids = (0..<1146).map { "fixture.statusItem|Example|slot:\($0)" }
        var modes = Modes()
        for (i, id) in ids.enumerated() {
            modes[id] = i % 55 == 0 ? (i % 3 == 0 ? .hidden : .alwaysHidden) : .visible
        }
        let reference = comparisonSort(ids, modes)
        func measure(_ name: String, _ group: ([String], Modes) -> [String]) {
            var samples = [Double]()
            for i in 0..<110 {
                let start = DispatchTime.now().uptimeNanoseconds
                let result = group(ids, modes)
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e3
                precondition(result == reference)
                if i >= 10 { samples.append(elapsed) }
            }
            samples.sort()
            print(name, String(format: "p50_us=%.2f p95_us=%.2f", samples[49], samples[94]))
        }
        print("rules=\(ids.count) samples=100 per method per round")
        for round in 1...3 {
            print("round=\(round)")
            if round.isMultiple(of: 2) {
                measure("partition", Policy.ordered)
                measure("comparison", comparisonSort)
            } else {
                measure("comparison", comparisonSort)
                measure("partition", Policy.ordered)
            }
        }
    }
}
