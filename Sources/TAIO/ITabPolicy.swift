import Foundation

struct ITabCandidate: Identifiable, Equatable {
    let id: String
    let pid: Int32
    let app: String
    let title: String
    let onDesktop: Bool
}

enum ITabPolicy {
    static func ordered(_ items: [ITabCandidate], currentID: String?, currentPID: Int32?, currentDesktop: Bool,
                        byApplication: Bool, recentFirst: Bool, history: [String]) -> [ITabCandidate] {
        let ranks = Dictionary(history.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        var result = items.filter { !currentDesktop || $0.onDesktop }
        result.sort {
            if $0.id == currentID { return $1.id != currentID }
            if $1.id == currentID { return false }
            if recentFirst, ranks[$0.id, default: Int.max] != ranks[$1.id, default: Int.max] {
                return ranks[$0.id, default: Int.max] < ranks[$1.id, default: Int.max]
            }
            let a = $0.app + "\n" + $0.title, b = $1.app + "\n" + $1.title
            if a != b { return a.localizedStandardCompare(b) == .orderedAscending }
            return $0.id < $1.id
        }
        if byApplication {
            var seen = Set<Int32>()
            result = result.filter { seen.insert($0.pid).inserted }
            if let index = result.firstIndex(where: { $0.pid == currentPID }) {
                result.insert(result.remove(at: index), at: 0)
            }
        }
        return result
    }
    static func next(_ index: Int, delta: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((index + delta) % count + count) % count
    }
    static func record(_ id: String, in history: [String]) -> [String] {
        [id] + history.filter { $0 != id }.prefix(499)
    }
}


/// A fixed page for the duration of a gesture. Only the visible thumbnails
/// are requested. A page change never reshuffles the underlying candidates.
struct ITabLayout {
    let columns: Int
    let pageSize: Int
    let thumbnail: CGSize
    let panel: CGSize
    let count: Int

    init(count: Int, visible: CGSize) {
        self.count = count
        let desired = count == 4 ? 2 : (count <= 6 ? min(3, count) : 4)
        columns = max(1, min(desired, Int((visible.width - 40) / 175)))
        let rows = min(max(1, Int((visible.height - 94) / 146)), 3, max(1, (count + columns - 1) / columns))
        pageSize = rows * columns
        let available = (visible.width - 68) / CGFloat(columns) - 16
        let width = max(1, min(count <= 3 ? 274 : 224, available))
        let height = max(1, min((width * 0.61).rounded(), (visible.height - 90) / CGFloat(rows) - 38))
        thumbnail = CGSize(width: width, height: height)
        panel = CGSize(width: (width + 16) * CGFloat(columns) + 16,
                       height: (height + 38) * CGFloat(rows) + 48)
    }

    func indices(around index: Int) -> Range<Int> {
        let start = max(0, min(index, max(count - 1, 0))) / pageSize * pageSize
        return start..<min(count, start + pageSize)
    }
}
