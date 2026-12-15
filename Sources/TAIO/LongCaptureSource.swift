import AppKit

struct LongCaptureSource: Equatable {
    let pid: pid_t
    let windowID: CGWindowID?
    var bounds: CGRect? = nil

    func matches(_ current: Self) -> Bool {
        pid == current.pid && windowID != nil && windowID == current.windowID &&
            (bounds == nil || bounds == current.bounds)
    }

    /// WindowServer geometry still works for canvases, web views and apps
    /// which expose no accessibility hierarchy. Ignore our own capture mask.
    static func at(_ point: CGPoint) -> Self? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return resolve(point, windows: windows)
    }

    static func resolve(_ point: CGPoint, windows: [[String: Any]]) -> Self? {
        let cursor = Int(CGWindowLevelForKey(.cursorWindow))
        for entry in windows {
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  pid > 0, pid != ProcessInfo.processInfo.processIdentifier,
                  let layer = entry[kCGWindowLayer as String] as? Int, layer >= 0,
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds), rect.contains(point),
                  let id = entry[kCGWindowNumber as String] as? CGWindowID else { continue }
            // WindowServer may publish the pointer itself above the app. It
            // follows the user across the selection, but never obscures it.
            if layer == cursor { continue }
            // Never choose a login, screen-saver or system overlay as the source.
            guard layer < Int(CGWindowLevelForKey(.mainMenuWindow)) else { return nil }
            return Self(pid: pid, windowID: id, bounds: rect)
        }
        return nil
    }
}
