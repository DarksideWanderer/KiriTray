import AppKit
import Foundation
import ServiceManagement
import SwiftUI

@MainActor
final class SystemActionsController: ObservableObject {
    static let shared = SystemActionsController()
    @Published private(set) var isKeepingAwake = false
    @Published var errorMessage: String?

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
                reason: "TAIO 用户启用保持唤醒"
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
        if let error { self.errorMessage = error[NSAppleScript.errorMessage] as? String ?? "无法清倒废纸篓" }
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
        showCleaningOverlay(title: "清洁屏幕模式", detail: "屏幕内容已遮罩，点击下方按钮结束。")
    }

    func cleanKeyboard() {
        showCleaningOverlay(title: "清洁键盘模式", detail: "键盘按键会被遮罩窗口拦截，点击下方按钮结束。")
    }

    func toggleDesktopFiles() {
        let domain = "com.apple.finder"
        let key = "CreateDesktop"
        let current = UserDefaults(suiteName: domain)?.object(forKey: key) as? Bool ?? true
        confirm(
            title: current ? "隐藏桌面文件？" : "显示桌面文件？",
            message: "Finder 会短暂刷新窗口，未保存的 Finder 临时状态可能关闭。",
            actionTitle: current ? "隐藏" : "显示"
        ) { [weak self] in
            self?.runDefaults(domain: domain, key: key, value: !current, restartApp: "Finder")
        }
    }

    func toggleDockAutoHide() {
        let domain = "com.apple.dock"
        let key = "autohide"
        let current = UserDefaults(suiteName: domain)?.object(forKey: key) as? Bool ?? false
        confirm(
            title: current ? "始终显示程序坞？" : "自动隐藏程序坞？",
            message: "程序坞会重新载入。",
            actionTitle: current ? "始终显示" : "自动隐藏"
        ) { [weak self] in
            self?.runDefaults(domain: domain, key: key, value: !current, restartApp: "Dock")
        }
    }

    func toggleMenuBarAutoHide() {
        let domain = "NSGlobalDomain"
        let key = "_HIHideMenuBar"
        let current = UserDefaults.standard.object(forKey: key) as? Bool ?? false
        confirm(
            title: current ? "始终显示菜单栏？" : "自动隐藏菜单栏？",
            message: "系统菜单栏会重新载入，部分第三方菜单栏图标可能短暂消失。",
            actionTitle: current ? "始终显示" : "自动隐藏"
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
        alert.addButton(withTitle: "取消")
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
                self?.errorMessage = message?.isEmpty == false ? message : "系统操作失败（\(process.terminationStatus)）"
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
            Button("结束清洁", action: close)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
    }
}
