import Foundation

/// Small patches retain the full vertical resolution of the 144-pixel-wide
/// sample. Blank areas and repeated patterns must not vote for a displacement.
extension LongCaptureSample {
    private struct Support {
        var count = 0
        var columns: UInt8 = 0
        var first = Int.max
        var last = 0

        mutating func record(_ y: Int, _ column: Int) {
            count += 1
            columns |= 1 << column
            first = min(first, y)
            last = max(last, y)
        }

        var distributed: Bool {
            count >= 6 && columns.nonzeroBitCount >= 2 && last - first >= 24
        }
    }

    private func landmark(_ y: Int, _ column: Int) -> UInt64? {
        var low = 255, high = 0
        var value: UInt64 = 0
        for row in y..<(y + 8) {
            let light = Int(signatures[row][column]) >> 2
            low = min(low, light)
            high = max(high, light)
            value = (value << 8) | UInt64(light)
        }
        return high - low >= 5 ? value : nil
    }

    // The brightness profile only nominates matches. Validate their RGB
    // samples too, so similarly coloured lines do not manufacture a scroll.
    private func matchesPatch(_ y: Int, _ next: Self, _ row: Int, _ column: Int) -> Bool {
        let inset = pixels.width / 32, width = pixels.width - inset * 2
        let left = column * width / 8, right = (column + 1) * width / 8
        let stride = pixels.width * 4, offset = (inset + left) * 4
        let length = (right - left) * 4
        return pixels.bytes.withUnsafeBufferPointer { a in
            next.pixels.bytes.withUnsafeBufferPointer { b in
                let lhs = a.baseAddress! + y * stride + offset
                let rhs = b.baseAddress! + row * stride + offset
                for r in 0..<8 where memcmp(lhs + r * stride, rhs + r * stride, length) != 0 {
                    return false
                }
                return true
            }
        }
    }

    /// One bit per patch. Only follow landmarks which actually moved with
    /// the document. A pinned toolbar or a playing video cannot establish one.
    func scrollingLandmarks(_ next: Self, delta: Int) -> [UInt8] {
        let h = pixels.height, margin = min(16, h / 12)
        guard pixels.width >= 32, h >= 64 else { return [] }
        var mask = [UInt8](repeating: 0, count: (h + 7) / 8)
        var support = Support()
        for y in stride(from: margin, through: h - max(margin, delta) - 8, by: 8) {
            for col in 0..<8 {
                guard let key = next.landmark(y, col), Self.hasDetail(key),
                      matchesPatch(y + delta, next, y, col), !matchesPatch(y, next, y, col) else { continue }
                mask[y / 8] |= 1 << col
                support.record(y, col)
            }
        }
        return support.distributed ? mask : []
    }

    /// A playing clip can have a convincing vertical pan. Require unchanged
    /// *textured* surroundings, not just a white margin or a fixed toolbar.
    func stationaryOutsideAnimation(_ next: Self, moving motion: Motion, tracking: [UInt8] = []) -> Bool {
        let h = pixels.height
        guard pixels.width >= 32, h >= 64 else { return false }
        var stationary = Support(), beside = Support()
        var active = 0, total = 0
        var tracked = 0, retained = 0
        var changed: UInt8 = 0, above: UInt8 = 0, below: UInt8 = 0
        let margin = min(16, h / 12)
        for y in stride(from: margin, through: h - margin - 8, by: 8) {
            for col in 0..<8 {
                total += 1
                let same = matchesPatch(y, next, y, col)
                if !tracking.isEmpty && tracking[y / 8] & (1 << col) != 0 {
                    tracked += 1
                    if same { retained += 1 }
                }
                if !same {
                    active += 1
                    changed |= 1 << col
                } else if let key = landmark(y, col), Self.hasDetail(key) {
                    stationary.record(y, col)
                    if y + 8 <= motion.rows.lowerBound { above |= 1 << col }
                    if y >= motion.rows.upperBound { below |= 1 << col }
                    if y >= motion.rows.lowerBound && y + 8 <= motion.rows.upperBound {
                        beside.record(y, col)
                    }
                }
            }
        }
        guard active * 10 <= total * 7, stationary.distributed else { return false }
        // Several distant animations can span the entire viewport. Without a
        // previous scroll to establish landmarks, require localized changes.
        if tracked > 0 { return retained * 4 >= tracked * 3 }
        // A narrow column can scroll between two stationary panes. Look for
        // still detail in the changed columns themselves before calling a pan.
        // Top and bottom toolbars alone are never enough to veto a scroll.
        if motion.rows.count * 3 > h * 2 {
            return above & below & changed != 0 && beside.count >= 3 && beside.last - beside.first >= h / 6
        }
        return stationary.last - stationary.first >= h / 6 && stationary.columns & changed != 0
    }

    // A single straight edge between two colours (toolbar, blank line, rule)
    // can remain identical even after the entire document has moved.
    private static func hasDetail(_ key: UInt64) -> Bool {
        let first = key & 255
        var second: UInt64?
        for row in 1..<8 {
            let value = (key >> (row * 8)) & 255
            if value == first { continue }
            if let second, value != second { return true }
            second = value
        }
        return false
    }

    /// The full-row matcher failed. Index each strip separately so a moving
    /// sidebar cannot bury text matches in the other seven. Memory is O(height)
    /// and no more screenshots or scroll events are needed.
    func regionMatch(_ next: Self, moving motion: Motion, consumed: Int) -> LongCaptureMatch? {
        let rows = motion.rows
        let maximum = rows.count - max(20, (rows.count * 3 + 9) / 10)
        guard maximum > 0, pixels.width >= 32 else { return nil }
        var votes: [Int: Support] = [:]
        var positions: [UInt64: Int] = [:]
        for col in 0..<8 {
            if Task.isCancelled { return nil }
            positions.removeAll(keepingCapacity: true)
            for y in rows.lowerBound...(rows.upperBound - 8) {
                guard let key = landmark(y, col) else { continue }
                positions[key] = positions[key] == nil ? y : -1
            }
            for y in stride(from: rows.lowerBound, through: rows.upperBound - 8, by: 4) {
                guard let key = next.landmark(y, col), let source = positions[key], source >= 0,
                      source != y, abs(source - y) <= maximum,
                      matchesPatch(source, next, y, col) else { continue }
                votes[source - y, default: Support()].record(y, col)
            }
        }
        guard let (delta, support) = votes.max(by: { $0.value.count < $1.value.count }),
              support.distributed, support.count * 3 >= votes.values.reduce(0, { $0 + $1.count }) * 2 else { return nil }
        if delta < 0 { return LongCaptureMatch(delta: delta, seam: 0, score: 0) }

        // Look between confirmed landmarks, including outside the middle half
        // of the overlap. A clean cut above/below a player keeps one video frame.
        let first = max(support.first, consumed - delta)
        let last = min(support.last + 7, rows.upperBound - delta - 1)
        guard first <= last else { return nil }
        let middle = rows.lowerBound + (rows.count - delta) / 2
        var cost = Double.infinity, seam = first
        for y in first...last {
            let error = difference(y + delta, next, y)
            let score = error + Double(abs(y - middle)) / Double(rows.count)
            if score < cost { cost = score; seam = y }
        }
        return LongCaptureMatch(delta: delta, seam: seam, score: 0)
    }
}
