// Read-only, macOS 15. Check real status windows against TAIO's saved layout.
// Run with the number of expected live hidden and visible movable icons.
// Names are used locally for matching; no content or images are captured.
import AppKit

func skip(_ message: String) -> Never {
    print("Unavailable: \(message)")
    exit(2)
}

guard CommandLine.arguments.count == 3,
      let expectedHidden = Int(CommandLine.arguments[1]), let expectedVisible = Int(CommandLine.arguments[2]),
      expectedHidden > 0, expectedVisible > 0 else { skip("MenuBarLayoutCheck hidden-count visible-count") }
guard NSRunningApplication.runningApplications(withBundleIdentifier: "com.better365.iBarPro").isEmpty else {
    skip("Another menu manager is running")
}
let instances = NSRunningApplication.runningApplications(withBundleIdentifier: "com.darkside.TAIO")
guard instances.count == 1, let pid = instances.first?.processIdentifier,
      let settings = UserDefaults(suiteName: "com.darkside.TAIO"),
      let data = settings.data(forKey: "TAIO.iBar.visibilityModes"),
      let modes = try? JSONDecoder().decode([String: String].self, from: data),
      let order = settings.stringArray(forKey: "TAIO.iBar.orderedItemIDs"),
      let windows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
else { skip("Expected one TAIO instance with a saved layout") }

var live = [String: CGRect]()
var boundary: CGRect?
var owners = [String: pid_t]()
var copies = [(pid_t, CGRect)]()
for window in windows {
    guard let layer = window[kCGWindowLayer as String] as? Int,
          [CGWindowLevelForKey(.statusWindow), CGWindowLevelForKey(.mainMenuWindow)].contains(Int32(layer)),
          let raw = window[kCGWindowBounds as String] as? NSDictionary,
          let frame = CGRect(dictionaryRepresentation: raw),
          (18...64).contains(frame.height), frame.width >= 8,
          let owner = window[kCGWindowOwnerPID as String] as? Int32 else { continue }
    let name = window[kCGWindowName as String] as? String ?? ""
    if owner == pid {
        if name == "TAIO.iBar.boundary" { boundary = frame }
        continue
    }
    if name.isEmpty || name == "System Status Item Clone" {
        if (window[kCGWindowIsOnscreen as String] as? Bool) == true { copies.append((owner, frame)) }
        continue
    }
    guard abs(frame.minY) <= 8 else { continue }
    // Match the manager's fallback for unregistered menu helpers as well.
    guard let bundle = NSRunningApplication(processIdentifier: owner)?.bundleIdentifier
            ?? (window[kCGWindowOwnerName as String] as? String),
          bundle != "com.apple.controlcenter", !["Siri", "Clock"].contains(name), frame.width <= 600,
          (window[kCGWindowIsOnscreen as String] as? Bool) == true || frame.origin != .zero else { continue }
    let key = "\(bundle)|\(name)"
    guard modes[key] != nil else { continue }
    guard live[key] == nil else { skip("Ambiguous window identities") }
    live[key] = frame
    owners[key] = owner
}
guard let boundary else { skip("Missing divider or window titles") }
guard abs(boundary.minY) <= 8 else { skip("Primary menu bar is offscreen. Retry on a regular desktop.") }
let groups = ["alwaysHidden", "hidden", "visible"].map { mode in
    order.filter { live[$0] != nil && modes[$0] == mode }
}
let hidden = groups[0] + groups[1]
let visible = groups[2]
guard hidden.count == expectedHidden, visible.count == expectedVisible, live.count == hidden.count + visible.count else {
    skip("Matched \(hidden.count) hidden and \(visible.count) visible. Check identities and active apps.")
}
let off = hidden.filter { live[$0]!.maxX <= min(0, boundary.minX + 1) }.count
let on = visible.filter { live[$0]!.minX >= max(0, boundary.maxX - 1) }.count
let ordered = live.keys.sorted { live[$0]!.midX < live[$1]!.midX } == hidden + visible
// A hidden original alone does not prove its secondary display mirror
// disappeared. Only attribute anonymous windows with an unambiguous match.
let leaked = copies.filter { owner, frame in
    let matches = live.keys.filter { owners[$0] == owner && abs(live[$0]!.width - frame.width) <= 1 }
    return !matches.isEmpty && matches.allSatisfy { hidden.contains($0) }
}.count
print("pid=\(pid) hidden=\(off)/\(expectedHidden) visible=\(on)/\(expectedVisible) order_matches=\(ordered) visible_hidden_copies=\(leaked)")
exit(off == expectedHidden && on == expectedVisible && ordered && leaked == 0 ? 0 : 1)
