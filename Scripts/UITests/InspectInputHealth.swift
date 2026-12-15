// Read-only own-process diagnostics. Does not install an event tap, read key
// contents, post input, activate windows or access another application's UI.
import AppKit
import CoreGraphics

let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.darkside.TAIO")
let pids = Set(apps.map(\.processIdentifier))
var count: UInt32 = 0
guard CGGetEventTapList(0, nil, &count) == .success else { fatalError("Cannot enumerate tap metadata") }
var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count))
let result = CGGetEventTapList(count, &taps, &count)
guard result == .success else { fatalError("Cannot read tap metadata: \(result)") }
let keyboardMask = [CGEventType.keyDown, .keyUp, .flagsChanged].reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
let own = taps.prefix(Int(count)).filter { pids.contains($0.tappingProcess) }
let records: [[String: Any]] = own.map {
    ["pid": $0.tappingProcess, "enabled": $0.enabled,
     "listenOnly": $0.options == .listenOnly,
     "includesKeyboard": $0.eventsOfInterest & keyboardMask != 0,
     "mask": String($0.eventsOfInterest, radix: 16),
     "maximumLatencyMicroseconds": $0.maxUsecLatency]
}
let output: [String: Any] = ["running": !pids.isEmpty, "taps": records,
    "mutableKeyboardTaps": own.filter { $0.options != .listenOnly && $0.eventsOfInterest & keyboardMask != 0 }.count]
let data = try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys])
print(String(decoding: data, as: UTF8.self))
