import CoreGraphics
import Foundation

/// Discovery still uses the complete list. During a gesture query only the
/// known window ID, and reject any reuse by another process.
enum MenuBarWindowQuery {
    static func frame(for id: CGWindowID, owner: pid_t) -> CGRect? {
        // CoreGraphics expects an array of raw window numbers, not NSNumbers.
        var number = UnsafeRawPointer(bitPattern: Int(id))
        guard id != kCGNullWindowID, let ids = CFArrayCreate(nil, &number, 1, nil),
              let info = CGWindowListCreateDescriptionFromArray(ids) as? [[String: Any]],
              let entry = info.first,
              (entry[kCGWindowNumber as String] as? UInt32) == id,
              (entry[kCGWindowOwnerPID as String] as? Int32) == owner,
              let raw = entry[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: raw)
    }

    /// Require two matching reads after a real displacement. Slow hosts can
    /// use the full 140 ms budget, fast moves return after two frames.
    static func waitForMove(_ id: CGWindowID, owner: pid_t, from initial: CGFloat) async -> Bool {
        var previous: CGFloat?
        for delay in [16, 16, 24, 36, 48] {
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return false }
            guard let x = frame(for: id, owner: owner)?.midX else { return false }
            if abs(x - initial) > 1, let previous, abs(x - previous) < 0.5 { return true }
            previous = x
        }
        return false
    }
}
