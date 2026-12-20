import Foundation

enum MenuBarVisibilityMode: String, CaseIterable, Identifiable, Codable {
    case visible
    case hidden
    case alwaysHidden

    var id: String { rawValue }
    var title: String {
        switch self {
        case .visible: L10n.tr("show")
        case .hidden: L10n.tr("hide")
        case .alwaysHidden: L10n.tr("always.hide")
        }
    }
    var symbol: String {
        switch self {
        case .visible: "eye"
        case .hidden: "eye.slash"
        case .alwaysHidden: "eye.slash.circle.fill"
        }
    }
}

/// Pure ordering policy shared by the supervisor and layout UI.
enum MenuBarLayoutPolicy {
    struct Entry {
        let id: String
        let frame: CGRect
        let mode: MenuBarVisibilityMode
    }

    /// Saved order is left to right. Start with the highest priority item
    /// (rightmost), then prepend lower priorities. macOS shifts the rest.
    /// Each call plans just one insertion against the latest physical frames.
    static func nextMove(_ entries: [Entry], boundary: CGRect, skipping failed: Set<String> = []) -> (id: String, target: CGPoint)? {
        guard !boundary.isEmpty, boundary.minX.isFinite else { return nil }
        let visible = entries.filter { $0.mode == .visible }
        let hidden = entries.filter { $0.mode != .visible }
        // Rescue misplaced visible items before collapsing anything. Keep
        // both hidden modes together in their prescribed relative order.
        for group in [visible, hidden] {
            if let item = group.last(where: { !failed.contains($0.id) && !onCorrectSide($0, boundary) }) {
                // Keep a run that has already been separated in saved order.
                // Insert remaining icons from right to left into that run.
                if item.mode != .visible {
                    let placed = group.filter { onCorrectSide($0, boundary) }
                    if !placed.isEmpty, zip(placed, placed.dropFirst()).allSatisfy({ $0.frame.maxX <= $1.frame.minX + 1 }) {
                        return editedItemMove(item.id, entries: group, boundary: boundary)
                    }
                }
                return prepend(item, to: group, boundary: boundary)
            }
        }
        // A failed move is still part of the layout. Don't reorder around
        // a stranded item or report a partial layout as synchronized.
        guard entries.allSatisfy({ onCorrectSide($0, boundary) }) else { return nil }
        for group in [hidden, visible] {
            // A suffix already in relative order needs no gesture. Recompute
            // it after every move so a restart or user interruption is safe.
            var right = CGFloat.infinity
            for item in group.reversed() {
                if item.frame.midX > right {
                    if !failed.contains(item.id) { return prepend(item, to: group, boundary: boundary) }
                    break
                }
                right = item.frame.midX
            }
        }
        return nil
    }

    /// A screen change can put the divider before an otherwise correctly
    /// ordered run. Move our own divider once, stopping before any visible,
    /// fixed or unknown window. A gap could contain another app's control.
    static func dividerInsertionTarget(_ entries: [Entry], boundary: CGRect, fixed: [CGRect]) -> CGPoint? {
        guard !boundary.isEmpty, boundary.minX >= 0, boundary.width < 1_000,
              entries.allSatisfy({ $0.frame.minX >= boundary.maxX - 1 }) else { return nil }
        guard let run = adjacentHiddenRun(entries, boundary: boundary, fixed: fixed), run.count >= 2 else { return nil }
        return CGPoint(x: run.end - 2, y: boundary.midY)
    }

    // Re-create just our own status item. AppKit positions it by distance
    // from the right edge; an exact tie inserts it BEFORE the last hidden
    // icon. Aim two points into the following item, then verify the result.
    static func dividerPosition(_ entries: [Entry], boundary: CGRect, fixed: [CGRect], screenWidth: CGFloat) -> CGFloat? {
        guard !boundary.isEmpty, boundary.maxX > 0, screenWidth.isFinite,
              !fixed.contains(where: { $0.maxX > 0 && $0.minX < boundary.maxX - 1 }),
              entries.allSatisfy({ $0.frame.minX >= boundary.maxX - 1 ||
                  ($0.mode != .visible && $0.frame.maxX <= boundary.minX + 1) }),
              let run = adjacentHiddenRun(entries, boundary: boundary, fixed: fixed),
              run.end + 2 < screenWidth else { return nil }
        return screenWidth - run.end - 2
    }

    private static func adjacentHiddenRun(_ entries: [Entry], boundary: CGRect, fixed: [CGRect]) -> (end: CGFloat, count: Int)? {
        let limit = fixed.filter { $0.maxX > 0 }.map(\.minX).min() ?? .infinity
        var edge = boundary.maxX
        var count = 0
        let right = entries.filter { $0.frame.minX >= boundary.maxX - 1 }
        for item in right.sorted(by: { $0.frame.minX < $1.frame.minX }) {
            guard item.mode != .visible, abs(item.frame.minX - edge) <= 1,
                  item.frame.maxX <= limit + 1 else { break }
            edge = item.frame.maxX
            count += 1
        }
        return count > 0 ? (edge, count) : nil
    }

    private static func prepend(_ item: Entry, to group: [Entry], boundary: CGRect) -> (id: String, target: CGPoint) {
        let first = group.lazy.filter { $0.id != item.id && onCorrectSide($0, boundary) }
            .map { $0.frame.minX }.min()
        let x: CGFloat
        if item.mode == .visible {
            // A point *inside* the first icon inserts after that icon on
            // macOS 15. Aim just inside the divider's trailing edge instead.
            if let first, onCorrectSide(item, boundary) {
                x = max(0, boundary.midX + 1, first - 2)
            } else {
                x = max(boundary.maxX + 2, (first ?? boundary.maxX) - 2)
            }
        } else {
            x = min(boundary.minX, first ?? boundary.minX) - 2
        }
        return (item.id, CGPoint(x: x, y: item.frame.midY))
    }

    private static func onCorrectSide(_ item: Entry, _ boundary: CGRect) -> Bool {
        item.mode == .visible
            ? item.frame.minX >= max(0, boundary.maxX - 1)
            : item.frame.maxX <= boundary.minX + 1
    }

    /// Move the edited item directly to its final slot instead of repairing adjacent inversions.
    static func editedItemMove(_ id: String, entries: [Entry], boundary: CGRect) -> (id: String, target: CGPoint)? {
        guard let item = entries.first(where: { $0.id == id }) else { return nil }
        let group = entries.filter { ($0.mode == .visible) == (item.mode == .visible) }
        guard let index = group.firstIndex(where: { $0.id == id }) else { return nil }
        let previous = group[..<index].last { onCorrectSide($0, boundary) }
        let next = group.dropFirst(index + 1).first { onCorrectSide($0, boundary) }
        let correctSide = onCorrectSide(item, boundary)
        if correctSide && (previous == nil || previous!.frame.midX < item.frame.midX) && (next == nil || item.frame.midX < next!.frame.midX) { return nil }
        let x: CGFloat
        if let next { x = next.frame.minX - 2 }
        else if let previous { x = previous.frame.maxX + 2 }
        else { x = item.mode == .visible ? boundary.maxX + 2 : boundary.minX - 2 }
        // Neighbours may themselves still be in the wrong section. Never use their
        // stale side of the boundary as the destination of an explicit hide/show.
        let target: CGFloat
        if item.mode == .visible {
            target = correctSide && next != nil ? max(0, boundary.midX + 1, x) : max(x, boundary.maxX + 2)
        } else {
            target = min(x, boundary.minX - 2)
        }
        return (id, CGPoint(x: target, y: item.frame.midY))
    }

    static func isSynchronized(_ entries: [Entry], boundary: CGRect) -> Bool {
        guard !boundary.isEmpty, boundary.minX.isFinite else { return false }
        return entries.allSatisfy { onCorrectSide($0, boundary) && ($0.mode == .visible || $0.frame.maxX <= 0) }
            && !zip(entries, entries.dropFirst()).contains { $0.frame.midX > $1.frame.midX }
    }

    /// Shrinking the available space affects everything left of the divider.
    /// An unrelated ordering error, or another hidden item still on the right,
    /// must never reveal an already correctly separated group.
    static func canCollapse(_ entries: [Entry], boundary: CGRect) -> Bool {
        guard !boundary.isEmpty, boundary.minX.isFinite else { return false }
        var hasHiddenOnLeft = false
        for item in entries {
            if item.frame.minX >= max(0, boundary.maxX - 1) { continue }
            guard item.mode != .visible, item.frame.maxX <= boundary.minX + 1 else { return false }
            hasHiddenOnLeft = true
        }
        return hasHiddenOnLeft
    }

    enum DividerChange: Equatable { case collapse, expand, keep }

    static func dividerChange(_ entries: [Entry], boundary: CGRect, fixed: [CGRect] = []) -> DividerChange {
        guard !boundary.isEmpty, !entries.isEmpty else { return .keep }
        let collapsed = boundary.minX < 0 && boundary.width >= 1_000
        if !collapsed && canCollapse(entries, boundary: boundary),
           !fixed.contains(where: { $0.maxX > 0 && $0.minX < boundary.maxX - 1 }) { return .collapse }
        // A pending show moves one item out. Expanding here would expose its neighbours.
        if collapsed && entries.allSatisfy({ $0.mode == .visible }) { return .expand }
        return .keep
    }

    static func ordered(_ ids: [String], modes: [String: MenuBarVisibilityMode]) -> [String] {
        // Stable three-way partition. Each ID, including old offline ones,
        // needs only one mode lookup, regardless of its position.
        var always = [String]()
        var hidden = [String]()
        var visible = [String]()
        for id in ids {
            switch modes[id] ?? .visible {
            case .alwaysHidden: always.append(id)
            case .hidden: hidden.append(id)
            case .visible: visible.append(id)
            }
        }
        if always.isEmpty && hidden.isEmpty { return ids }
        return always + hidden + visible
    }

    static func reordered(_ ids: [String], moving source: String, relativeTo target: String, after: Bool, modes: [String: MenuBarVisibilityMode]) -> [String] {
        guard source != target, ids.contains(source), ids.contains(target),
              (modes[source] ?? .visible) == (modes[target] ?? .visible) else { return ids }
        var result = ids.filter { $0 != source }
        guard let index = result.firstIndex(of: target) else { return ids }
        result.insert(source, at: index + (after ? 1 : 0))
        return ordered(result, modes: modes)
    }

    static func merge(saved: [String], discovered: [String]) -> [String] {
        var seen = Set<String>()
        return (saved + discovered).filter { seen.insert($0).inserted }
    }
}
