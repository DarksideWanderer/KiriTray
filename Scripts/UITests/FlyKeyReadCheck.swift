import AppKit
@testable import TAIO

// No activation or key events. Report counts only, never log menu text.
guard AXIsProcessTrusted() else { print("Accessibility unavailable"); exit(2) }
var checked = 0
for bundle in ["com.apple.finder","com.google.Chrome","com.microsoft.VSCode","com.apple.Safari"] {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else { continue }
    let pid = app.processIdentifier
    let started = ContinuousClock.now
    let entries = FlyKeyMenuReader().readMenuShortcuts(pid: pid, appName: bundle)
    let invalid = entries.filter { e in
        e.shortcut.unicodeScalars.contains { $0.properties.generalCategory == .privateUse || $0.value == 0xfffd || CharacterSet.controlCharacters.contains($0) }
    }
    print("\(bundle) shortcuts=\(entries.count) invalid=\(invalid.count) elapsed=\(started.duration(to: .now))")
    guard !entries.isEmpty, invalid.isEmpty else { exit(1) }
    checked += 1
}
if checked == 0 { exit(2) }
