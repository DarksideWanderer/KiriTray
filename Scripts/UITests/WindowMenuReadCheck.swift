import AppKit
@testable import TAIO

/// Exercise the same AX readers as iDock, iTab and FlyKey against a child
/// process. Do not post shortcut events, activate an app or scan user windows.
@main @MainActor
enum WindowMenuReadCheck {
    static func main() throws {
        if CommandLine.arguments.dropFirst().first == "--fixture" {
            showFixture()
            return
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        guard AXIsProcessTrusted(), let executable = Bundle.main.executableURL else {
            print("Accessibility unavailable")
            exit(2)
        }
        let child = Process()
        child.executableURL = executable
        child.arguments = ["--fixture"]
        try child.run()
        let result = check(pid: child.processIdentifier)
        if child.isRunning { child.terminate() }
        exit(result ? 0 : 1)
    }

    static func check(pid: pid_t) -> Bool {
        let scanner = ITabScanner()
        for _ in 0..<35 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            let first = scanner.scan(only: pid)
            guard first.count == 2 else { continue }
            let second = scanner.scan(only: pid)
            let stable = Set(first.map(\.id)) == Set(second.map(\.id))
                && Set(second.compactMap(\.number)).count == 2
                && second.allSatisfy { $0.pid == pid }
                && Set(second.map(\.title)) == ["Fixture A", "Fixture B"]
            let commands = FlyKeyMenuReader().readMenuShortcuts(pid: pid, appName: "Fixture")
            let shortcut = commands.contains { $0.title == "Sample command" && $0.shortcut.uppercased() == "⇧⌘D" }
            let canObserve = WindowFocusObservation(pid: pid) { _ in } != nil
            print("windows=\(first.count) stable=\(stable) shortcut=\(shortcut) focusObserver=\(canObserve)")
            let keys = Set(commands.map(\.shortcut))
            print("Decoded \(keys.sorted())")
            return stable && shortcut && canObserve && ["⌥⌘↑", "⌥⌘F12", "⌥⌘⌫", "⌥⌘→"].allSatisfy(keys.contains)
        }
        print("Did not find two fixture windows")
        return false
    }

    static func showFixture() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let menu = NSMenu()
        let item = menu.addItem(withTitle: "Fixture", action: nil, keyEquivalent: "")
        let actions = NSMenu(title: "Fixture")
        let command = actions.addItem(withTitle: "Sample command", action: nil, keyEquivalent: "d")
        command.keyEquivalentModifierMask = [.command, .shift]
        for (label, code) in [("Up", 0xf700), ("F12", 0xf70f), ("Delete", 0x7f), ("Right", 0xf703)] {
            let key = actions.addItem(withTitle: label, action: nil, keyEquivalent: String(UnicodeScalar(code)!))
            key.keyEquivalentModifierMask = [.option, .command]
        }
        item.submenu = actions
        app.mainMenu = menu
        let windows = ["Fixture A", "Fixture B"].map { title in
            let window = NSWindow(contentRect: NSRect(x: 60, y: 50, width: 200, height: 120),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = title
            window.alphaValue = 0
            window.orderBack(nil)
            return window
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { exit(0) }
        withExtendedLifetime(windows) { app.run() }
    }
}
