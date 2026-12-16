import AppKit
import ApplicationServices

// Verify only the dedicated TAIO "应用混音" status item. Do not use mouse
// coordinates, switch applications, or interact with any audio controls.
func value(_ owner: AXUIElement, _ key: String) -> CFTypeRef? {
    var result: CFTypeRef?
    AXUIElementSetMessagingTimeout(owner, 0.3)
    guard AXUIElementCopyAttributeValue(owner, key as CFString, &result) == .success else { return nil }
    return result
}
func labels(_ element: AXUIElement) -> [String] {
    [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXIdentifierAttribute,
     kAXValueAttribute].compactMap { value(element, $0) as? String }.filter { !$0.isEmpty }
}
func children(_ owner: AXUIElement) -> [AXUIElement] {
    (value(owner, kAXChildrenAttribute) as? [AXUIElement]) ?? []
}
func containsMixer(_ element: AXUIElement, _ depth: Int = 0) -> Bool {
    if labels(element).contains("taio.mixer.apps") { return true }
    return depth < 20 && children(element).contains { containsMixer($0, depth + 1) }
}
guard AXIsProcessTrusted(),
      let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.darkside.TAIO").first,
      app.bundleURL?.path == URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appending(path: ".build/preview/KiriTray.app").path else {
    print("KiriTray preview or AX unavailable"); exit(2)
}
let root = AXUIElementCreateApplication(app.processIdentifier)
guard let raw = value(root, kAXExtrasMenuBarAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else {
    print("No status items"); exit(2)
}
let bar = unsafeBitCast(raw, to: AXUIElement.self)
let items = children(bar)
for item in items {
    var point = CGPoint.zero
    if let pos = value(item, kAXPositionAttribute), CFGetTypeID(pos) == AXValueGetTypeID() {
        AXValueGetValue(unsafeBitCast(pos, to: AXValue.self), .cgPoint, &point)
    }
    print("KiriTray status item", labels(item), point)
}
let matching = items.filter { labels($0).contains("taio.mixer.status") }
guard matching.count == 1, let item = matching.first else { print("No unambiguous mixer button"); exit(2) }
guard let pos = value(item, kAXPositionAttribute), CFGetTypeID(pos) == AXValueGetTypeID() else { exit(2) }
var origin = CGPoint.zero
guard AXValueGetValue(unsafeBitCast(pos, to: AXValue.self), .cgPoint, &origin),
      NSScreen.screens.contains(where: { screen in
          guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
          return CGDisplayBounds(number.uint32Value).contains(origin)
      }) else { print("Mixer icon is offscreen"); exit(2) }
guard CommandLine.arguments.contains("--toggle") else { exit(0) }
func visibleWindows() -> [[String: Any]] {
    (CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [])
        .filter { ($0[kCGWindowOwnerPID as String] as? Int32) == app.processIdentifier }
}
func number(_ window: [String: Any]) -> UInt32 { window[kCGWindowNumber as String] as? UInt32 ?? 0 }
func hasPanel(_ windows: [[String: Any]]) -> Bool {
    windows.contains { window in
        guard let raw = window[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: raw) else { return false }
        return (610...700).contains(frame.width) && (400...500).contains(frame.height)
    }
}
let before = visibleWindows()
guard !hasPanel(before), AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else { print("Button already open or unavailable"); exit(2) }
Thread.sleep(forTimeInterval: 0.8)
let new = visibleWindows().filter { !Set(before.map(number)).contains(number($0)) }
var ax = (value(root, kAXWindowsAttribute) as? [AXUIElement] ?? []).contains { containsMixer($0) }
for entry in new {
    if let data = entry[kCGWindowBounds as String] as? NSDictionary, let rect = CGRect(dictionaryRepresentation: data) {
        print("Panel size",rect.size)
        guard hasPanel([entry]) else { continue }
        var part: AXUIElement?
        if AXUIElementCopyElementAtPosition(root, Float(rect.midX), Float(rect.midY), &part) == .success {
            for _ in 0..<12 {
                guard let element = part else { break }
                var owner: pid_t = 0
                guard AXUIElementGetPid(element, &owner) == .success, owner == app.processIdentifier else { break }
                if containsMixer(element) { ax = true; break }
                guard let parent = value(element, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
                part = unsafeBitCast(parent, to: AXUIElement.self)
            }
        }
    }
}
print("Dedicated window visible=\(hasPanel(new)), AX mixing controls=\(ax)")
guard hasPanel(new) else { print("Could not verify the panel"); exit(1) }
if hasPanel(visibleWindows()) { _ = AXUIElementPerformAction(item, kAXPressAction as CFString) }
Thread.sleep(forTimeInterval: 0.45)
guard !hasPanel(visibleWindows()) else { print("Did not close"); exit(1) }
print("Panel closed.")
if !ax { exit(3) }
