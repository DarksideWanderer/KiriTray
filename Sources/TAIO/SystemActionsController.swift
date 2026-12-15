import AppKit
import Foundation
import ServiceManagement
import SwiftUI

@MainActor
final class SystemActionsController: ObservableObject {
    static let shared = SystemActionsController()
    @Published private(set) var isKeepingAwake = false
    private(set) var permissionIssue: PermissionID?
    @Published var errorMessage: String? {
        didSet { if errorMessage == nil { permissionIssue = nil } }
    }

    private var activity: NSObjectProtocol?
    private var cleaningOverlay: CleaningOverlayController?

    func toggleKeepAwake() {
        if let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
            isKeepingAwake = false
        } else {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled, .idleDisplaySleepDisabled, .userInitiated],
                reason: L10n.tr("taio.user.enabled.keep.awake")
            )
            isKeepingAwake = true
        }
    }

    func startScreenSaver() {
        let url = URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app")
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { [weak self] _, error in
            Task { @MainActor in self?.errorMessage = error?.localizedDescription }
        }
    }

    func sleepDisplay() {
        run("/usr/bin/pmset", arguments: ["displaysleepnow"])
    }

    func toggleSystemAppearance() {
        run("/usr/bin/osascript", arguments: [
            "-e",
            "tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode"
        ])
    }

    func lockScreen() {
        run("/usr/bin/osascript", arguments: [
            "-e",
            "tell application \"System Events\" to keystroke \"q\" using {control down, command down}"
        ])
    }

    func emptyTrash() {
        let script = NSAppleScript(source: "tell application \"Finder\" to empty trash")
        var error: NSDictionary?
        script?.executeAndReturnError(&error)
        if let error {
            let code = (error[NSAppleScript.errorNumber] as? NSNumber)?.intValue
            permissionIssue = code == -1743 || code == -1744 ? .automation : nil
            self.errorMessage = error[NSAppleScript.errorMessage] as? String ?? L10n.tr("cannot.empty.trash")
        }
    }

    func openActivityMonitor() {
        openApplication("/System/Applications/Utilities/Activity Monitor.app")
    }

    func openSystemInformation() {
        openApplication("/System/Applications/Utilities/System Information.app")
    }

    func openDiskUtility() {
        openApplication("/System/Applications/Utilities/Disk Utility.app")
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func openFocusSettings() {
        openSettings("x-apple.systempreferences:com.apple.Focus-Settings.extension")
    }

    func cleanScreen() {
        showCleaningOverlay(title: L10n.tr("screen.cleaning"), detail: L10n.tr("screen.covered.click.below.to.finish"))
    }

    func cleanKeyboard() {
        showCleaningOverlay(title: L10n.tr("keyboard.cleaning"), detail: L10n.tr("the.overlay.intercepts.keystrokes.click.below.to.finish"))
    }

    func toggleDesktopFiles() {
        let domain = "com.apple.finder"
        let key = "CreateDesktop"
        let current = UserDefaults(suiteName: domain)?.object(forKey: key) as? Bool ?? true
        confirm(
            title: current ? L10n.tr("hide.desktop.files") : L10n.tr("show.desktop.files"),
            message: L10n.tr("finder.will.refresh.unsaved.temporary.finder.state.may"),
            actionTitle: current ? L10n.tr("hide") : L10n.tr("show")
        ) { [weak self] in
            self?.runDefaults(domain: domain, key: key, value: !current, restartApp: "Finder")
        }
    }

    func toggleDockAutoHide() {
        let domain = "com.apple.dock"
        let key = "autohide"
        let current = UserDefaults(suiteName: domain)?.object(forKey: key) as? Bool ?? false
        confirm(
            title: current ? L10n.tr("always.show.dock") : L10n.tr("auto.hide.dock.systemactionscontroller"),
            message: L10n.tr("dock.will.reload"),
            actionTitle: current ? L10n.tr("always.show") : L10n.tr("auto.hide")
        ) { [weak self] in
            self?.runDefaults(domain: domain, key: key, value: !current, restartApp: "Dock")
        }
    }

    func toggleMenuBarAutoHide() {
        let domain = "NSGlobalDomain"
        let key = "_HIHideMenuBar"
        let current = UserDefaults.standard.object(forKey: key) as? Bool ?? false
        confirm(
            title: current ? L10n.tr("always.show.menu.bar") : L10n.tr("auto.hide.menu.bar"),
            message: L10n.tr("the.menu.bar.will.reload.some.icons.may"),
            actionTitle: current ? L10n.tr("always.show") : L10n.tr("auto.hide")
        ) { [weak self] in
            self?.runDefaults(domain: domain, key: key, value: !current, restartApp: "SystemUIServer")
        }
    }

    func openBatterySettings() {
        openSettings("x-apple.systempreferences:com.apple.Battery-Settings.extension")
    }

    func openDisplaySettings() {
        openSettings("x-apple.systempreferences:com.apple.Displays-Settings.extension")
    }

    private func openSettings(_ value: String) {
        guard let url = URL(string: value) else { return }
        NSWorkspace.shared.open(url)
    }

    private func openApplication(_ path: String) {
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init()) { [weak self] _, error in
            Task { @MainActor in self?.errorMessage = error?.localizedDescription }
        }
    }

    private func showCleaningOverlay(title: String, detail: String) {
        cleaningOverlay?.close()
        let controller = CleaningOverlayController(title: title, detail: detail)
        controller.onClose = { [weak self] in self?.cleaningOverlay = nil }
        cleaningOverlay = controller
        controller.show()
    }

    private func confirm(title: String, message: String, actionTitle: String, action: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: actionTitle)
        alert.addButton(withTitle: L10n.tr("cancel"))
        if alert.runModal() == .alertFirstButtonReturn { action() }
    }

    private func runDefaults(domain: String, key: String, value: Bool, restartApp: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        process.arguments = ["write", domain, key, "-bool", value ? "true" : "false"]
        process.terminationHandler = { _ in
            let restart = Process()
            restart.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            restart.arguments = [restartApp]
            try? restart.run()
        }
        do { try process.run() }
        catch { errorMessage = error.localizedDescription }
    }

    private func run(_ executable: String, arguments: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let errorPipe = Pipe()
        process.standardError = errorPipe
        process.terminationHandler = { [weak self] process in
            guard process.terminationStatus != 0 else { return }
            let data = errorPipe.fileHandleForReading.readDataToEndOfFile()
            let message = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            Task { @MainActor in
                if executable == "/usr/bin/osascript", let message {
                    // osascript reports the Apple Event result code in parentheses.
                    if message.hasSuffix("(-1743)") || message.hasSuffix("(-1744)") {
                        self?.permissionIssue = .automation
                    } else if arguments.last?.contains("keystroke") == true && !AXIsProcessTrusted() {
                        self?.permissionIssue = .accessibility
                    } else {
                        self?.permissionIssue = nil
                    }
                }
                self?.errorMessage = message?.isEmpty == false ? message : L10n.tr("system.action.failed", "\(process.terminationStatus)")
            }
        }
        do { try process.run() }
        catch { errorMessage = error.localizedDescription }
    }
}

@MainActor
private final class CleaningOverlayController: NSObject, NSWindowDelegate {
    let title: String
    let detail: String
    var onClose: (() -> Void)?
    private var panels: [NSPanel] = []

    init(title: String, detail: String) {
        self.title = title
        self.detail = detail
    }

    func show() {
        for screen in NSScreen.screens {
            let panel = CleaningPanel(
                contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.backgroundColor = .black
            panel.isOpaque = true
            panel.hasShadow = false
            panel.contentView = NSHostingView(rootView: CleaningOverlayView(title: title, detail: detail, close: { [weak self] in self?.close() }))
            panel.delegate = self
            panels.append(panel)
            panel.orderFrontRegardless()
        }
    }

    func close() {
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        onClose?()
        onClose = nil
    }

    func windowWillClose(_ notification: Notification) {
        close()
    }
}

private final class CleaningPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { orderOut(nil); return }
        // Keep key events away from the underlying frontmost app while cleaning.
    }
}

private struct CleaningOverlayView: View {
    let title: String
    let detail: String
    let close: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "sparkles")
                .font(.system(size: 58, weight: .light))
                .foregroundStyle(.white.opacity(0.82))
            Text(title).font(.largeTitle.bold()).foregroundStyle(.white)
            Text(detail).foregroundStyle(.white.opacity(0.65))
            Button(L10n.tr("finish.cleaning"), action: close)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
    }
}
