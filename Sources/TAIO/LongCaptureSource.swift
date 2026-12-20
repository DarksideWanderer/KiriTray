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

    // BetterDisplay's full-display filter sits immediately below the pointer.
    // Never skip arbitrary high windows, or even a normal BetterDisplay panel.
    static func isDisplayFilter(layer: Int, bounds: CGRect, display: @autoclosure () -> CGRect?,
                                bundleID: @autoclosure () -> String?) -> Bool {
        layer == Int(CGWindowLevelForKey(.cursorWindow)) - 1 &&
            bounds == display() && bundleID() == "pro.betterdisplay.BetterDisplay"
    }

    private static func displayBounds(at point: CGPoint) -> CGRect? {
        var id = CGDirectDisplayID(), count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 1, &id, &count) == .success, count == 1 else { return nil }
        return CGDisplayBounds(id)
    }

    static func resolve(_ point: CGPoint, windows: [[String: Any]],
                        displayAt: (CGPoint) -> CGRect? = displayBounds(at:),
                        bundleID: (pid_t) -> String? = { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }) -> Self? {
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
            if isDisplayFilter(layer: layer, bounds: rect, display: displayAt(point), bundleID: bundleID(pid)) { continue }
            // Never choose a login, screen-saver or system overlay as the source.
            guard layer < Int(CGWindowLevelForKey(.mainMenuWindow)) else { return nil }
            return Self(pid: pid, windowID: id, bounds: rect)
        }
        return nil
    }
}
