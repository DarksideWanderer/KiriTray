import AppKit
import ApplicationServices
import FinderSync
import SwiftUI

@MainActor
final class FinderContextController: NSObject, ObservableObject {
    let tools = FinderToolsStore()
    let access = FinderFileAccess()
    @Published var enabled = UserDefaults.standard.object(forKey: "TAIO.Finder.enabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "TAIO.Finder.enabled")
            publishConfiguration()
            installMonitor()
        }
    }
    @Published var includeExternal = UserDefaults.standard.object(forKey: "TAIO.Finder.external") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(includeExternal, forKey: "TAIO.Finder.external")
            publishConfiguration()
        }
    }
    @Published var cloudModifier = UserDefaults.standard.string(forKey: "TAIO.Finder.modifier") ?? "shift" { didSet { UserDefaults.standard.set(cloudModifier, forKey: "TAIO.Finder.modifier"); updateMonitorConfiguration() } }
    @Published var modifierMenu = UserDefaults.standard.object(forKey: "TAIO.Finder.cloudMenu") as? Bool ?? true { didSet { UserDefaults.standard.set(modifierMenu, forKey: "TAIO.Finder.cloudMenu"); installMonitor() } }
    @Published var middleClick = UserDefaults.standard.bool(forKey: "TAIO.Finder.middleClick") { didSet { UserDefaults.standard.set(middleClick, forKey: "TAIO.Finder.middleClick"); installMonitor() } }
    @Published private(set) var monitorStatus = "尚未启动"
    @Published private(set) var operationStatus = ""
    @Published var errorMessage: String?
    @Published var isWorking = false
    var onScreenshot: (() -> Void)?
    var onScan: ((URL) -> Void)?
    var onSettings: (() -> Void)?
    private lazy var mouseMonitor = FinderMouseMonitor(onOpen: { [weak self] point in
        DispatchQueue.main.async { self?.showCloudMenu(at: point) }
    }, onStatus: { [weak self] status in
        DispatchQueue.main.async { self?.monitorStatus = status }
    })
    private var workspaceObserver: NSObjectProtocol?
    private var busyMenu = false { didSet { updateMonitorConfiguration() } }
    private var task: Task<Void, Never>?
    private var token: String
    private let shared = UserDefaults(suiteName: FinderMenuConfiguration.suite) ?? .standard
    private var lastPublishedConfiguration: FinderMenuConfiguration?

    override init() {
        token = UserDefaults.standard.string(forKey: "TAIO.Finder.requestToken") ?? UUID().uuidString
        super.init()
        UserDefaults.standard.set(token, forKey: "TAIO.Finder.requestToken")
        tools.onSelectedDirectory = { [weak self] url in
            try? self?.access.remember(url)
        }
        tools.onCommonDirectoriesChanged = { [weak self] in self?.publishConfiguration() }
        access.onGrantsChanged = { [weak self] in self?.publishConfiguration() }
        publishConfiguration()
        installMonitor()
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateMonitorConfiguration() }
            }
    }
    var extensionEnabled: Bool { FIFinderSyncController.isExtensionEnabled }
    var configuration: FinderMenuConfiguration {
        var roots = enabled ? [FileManager.default.homeDirectoryForCurrentUser.path] : []
        if enabled && includeExternal { roots.append("/Volumes") }
        if enabled { roots += access.grants.map(\.path) }
        return FinderMenuConfiguration(token: token, roots: Array(Set(roots)).sorted(), directories: tools.commonDirectories.map { .init(id: $0.id.uuidString, name: $0.name, path: $0.path) })
    }
    private func publishConfiguration() {
        let value = configuration
        guard lastPublishedConfiguration != value, let data = try? JSONEncoder().encode(value) else { return }
        shared.set(data, forKey: FinderMenuConfiguration.key)
        lastPublishedConfiguration = value
    }
    func openExtensionSettings() { FIFinderSyncController.showExtensionManagementInterface() }
    func checkFinderAutomation() {
        guard !busyMenu, !isWorking else { return }
        busyMenu = true
        operationStatus = "正在检查 TAIO 控制 Finder 的权限…"
        Task {
            defer { busyMenu = false }
            do {
                try await BackgroundWork.run { try FinderContextReader.authorizeFinder() }
                operationStatus = "已允许 TAIO 控制 Finder"
            } catch { operationStatus = error.localizedDescription }
        }
    }
    func cancel() { task?.cancel(); operationStatus = "正在取消；已完成的文件保留" }
    func handleURL(_ url: URL) {
        do { execute(try FinderMenuRequest.decode(url, token: token)) }
        catch { errorMessage = "右键请求无效或已过期，请重新打开 Finder 右键菜单。" }
    }
    @objc private func menuAction(_ sender: NSMenuItem) {
        guard let request = sender.representedObject as? FinderMenuRequest else { return }
        execute(request)
    }
    private func execute(_ request: FinderMenuRequest) {
        guard enabled, (try? request.validated(token: token)) != nil else { return }
        let directory = URL(fileURLWithPath: request.directory, isDirectory: true)
        let selected = request.selected.map { URL(fileURLWithPath: $0) }
        switch request.action {
        case "settings": onSettings?()
        case "screenshot": onScreenshot?()
        case "copyPath":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString((selected.isEmpty ? [directory] : selected).map(\.path).joined(separator: "\n"), forType: .string)
        case "terminal":
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { errorMessage = "找不到终端应用"; return }
            NSWorkspace.shared.open([directory], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        case "scan":
            let lease = FinderAccessLease(bookmarks: access.grants.map(\.bookmark))
            onScan?(directory)
            // Disk scanner retains its own security scope for the duration of its task.
            withExtendedLifetime(lease) {}
        case "toggleHidden": setFinderHiddenFiles(nil)
        case "showHidden", "hideHidden": setFinderHiddenFiles(request.action == "showHidden")
        case "addCommon":
            tools.addCommonDirectory(directory)
            if let error = tools.errorMessage { errorMessage = error; tools.errorMessage = nil }
        case "openCommon":
            guard let entry = tools.commonDirectories.first(where: { $0.id.uuidString == request.parameter }) else { return }
            let lease = FinderAccessLease(bookmarks: access.grants.map(\.bookmark))
            NSWorkspace.shared.open(entry.url); withExtendedLifetime(lease) {}
        case "compress":
            guard !selected.isEmpty else { return }
            let tar = request.parameter == "tar.gz"
            NSApp.activate(ignoringOtherApps: true)
            let panel = NSSavePanel(); panel.directoryURL = directory
            panel.nameFieldStringValue = (selected.count == 1 ? selected[0].lastPathComponent : "归档") + (tar ? ".tar.gz" : ".zip")
            panel.prompt = "压缩"
            panel.message = "压缩选中的项目；云端文件会先读取到本地，同名目标不会覆盖。"
            guard panel.runModal() == .OK, let destination = panel.url else { return }
            try? access.remember(destination.deletingLastPathComponent())
            perform(label: "正在读取文件并压缩…", path: destination.path) {
                [try await FinderArchive.create(items: selected, destination: destination, tarGzip: tar)]
            }
        case "newFile":
            guard let template = tools.allTemplates.first(where: { $0.id == request.parameter }) else { return }
            perform(label: "正在新建文件…", path: directory.path) {
                if let url = template.customURL { try await FinderFileOperations.prepareCloudRead(url) }
                return [try FinderFileOperations.createInDirectory(directory, fileName: template.fileName, contents: template.contents ?? Data(), template: template.customURL)]
            }
        case "sendCopy", "sendMove":
            guard !selected.isEmpty, let entry = tools.commonDirectories.first(where: { $0.id.uuidString == request.parameter }) else { return }
            let move = request.action == "sendMove"
            perform(label: move ? "正在移动文件…" : "正在复制文件…", path: entry.path) {
                var completed: [URL] = []
                for source in selected {
                    try Task.checkCancellation()
                    if !move { try await FinderFileOperations.prepareCloudRead(source) }
                    completed.append(try FinderFileOperations.transfer(source: source, to: entry.url, move: move))
                }
                return completed
            }
        default: break
        }
    }
    private func perform(label: String, path: String, operation: @escaping @Sendable () async throws -> [URL]) {
        guard !isWorking else { errorMessage = "请等待当前文件操作完成，或先取消。"; return }
        let bookmarks = access.grants.map(\.bookmark)
        isWorking = true; operationStatus = label
        task = Task {
            do {
                let worker = Task.detached(priority: .userInitiated) {
                    let lease = FinderAccessLease(bookmarks: bookmarks)
                    defer { withExtendedLifetime(lease) {} }
                    return try await operation()
                }
                let result = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                operationStatus = "已完成 \(result.count) 个项目"
                NSWorkspace.shared.activateFileViewerSelecting(result)
            } catch is CancellationError {
                operationStatus = "已取消；已完成的文件保留"
            } catch {
                errorMessage = FinderFileOperations.explain(error, path: path)
                operationStatus = "操作未全部完成；已完成项目保留，未覆盖同名文件"
            }
            isWorking = false
        }
    }
    private func setFinderHiddenFiles(_ requested: Bool?) {
        // Finder's supported keyboard shortcut updates its live windows immediately.
        // Never restart Finder automatically: it may be copying files for the user.
        let domain = "com.apple.finder" as CFString
        CFPreferencesAppSynchronize(domain)
        let current = (CFPreferencesCopyAppValue("AppleShowAllFiles" as CFString, domain) as? NSNumber)?.boolValue ?? false
        let visible = requested ?? !current
        guard current != visible else {
            operationStatus = visible ? "Finder 已显示隐藏文件" : "Finder 已不显示隐藏文件"
            return
        }
        guard AXIsProcessTrusted(), let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else {
            errorMessage = "即时切换需要辅助功能权限。也可在 Finder 按 ⇧⌘. 切换隐藏文件显示。"
            return
        }
        finder.activate()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" else {
                self?.errorMessage = "Finder 尚未激活，请回到 Finder 后重试。"; return
            }
            for type: CGEventType in [.keyDown, .keyUp] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: 47, keyDown: type == .keyDown)
                event?.flags = [.maskCommand, .maskShift]
                event?.setIntegerValueField(.eventSourceUserData, value: MenuBarInteraction.eventTag)
                event?.post(tap: .cghidEventTap)
            }
            if let flags = CGEvent(keyboardEventSource: nil, virtualKey: 55, keyDown: false) {
                flags.type = .flagsChanged
                flags.flags = MenuBarInteraction.shared.modifierFlags
                flags.setIntegerValueField(.eventSourceUserData, value: MenuBarInteraction.eventTag)
                flags.post(tap: .cghidEventTap)
            }
            try? await Task.sleep(for: .milliseconds(250))
            CFPreferencesAppSynchronize(domain)
            let after = (CFPreferencesCopyAppValue("AppleShowAllFiles" as CFString, domain) as? NSNumber)?.boolValue ?? false
            self?.operationStatus = after == visible ? (visible ? "已显示隐藏文件" : "已不显示隐藏文件") : "切换请求已发送，请在 Finder 确认结果"
        }
    }
    private func showCloudMenu(at point: CGPoint) {
        guard !busyMenu else { return }; busyMenu = true
        operationStatus = "正在读取 Finder 选中项目…"
        Task {
            defer { busyMenu = false }
            do {
                let value = try await BackgroundWork.run { try FinderContextReader.read() }
                // Do not open a stale Finder menu after the user switches applications.
                guard enabled, NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" else { return }
                let context = FinderMenuRequest(token: token, action: "settings", directory: value.directory, selected: value.selected)
                let menu = FinderContextMenu.make(context: context, configuration: configuration, target: self, selector: #selector(menuAction(_:)))
                operationStatus = ""
                let screenHeight = NSScreen.screens.first?.frame.maxY ?? 0
                menu.popUp(positioning: nil, at: NSPoint(x: point.x, y: screenHeight - point.y), in: nil)
            } catch {
                let message = error.localizedDescription
                operationStatus = message
                guard enabled, NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" else { return }
                // A hidden main window cannot display an alert. Explain the
                // failure at the gesture without executing against a stale URL.
                let menu = NSMenu()
                menu.addItem(withTitle: message, action: nil, keyEquivalent: "")
                let settings = menu.addItem(withTitle: "打开超级右键设置…", action: #selector(openMenuSettings), keyEquivalent: "")
                settings.target = self
                let height = NSScreen.screens.first?.frame.maxY ?? 0
                menu.popUp(positioning: nil, at: NSPoint(x: point.x, y: height - point.y), in: nil)
            }
        }
    }
    @objc private func openMenuSettings() { onSettings?() }
    private func updateMonitorConfiguration() {
        let modifier: CGEventFlags = cloudModifier == "option" ? .maskAlternate : cloudModifier == "command" ? .maskCommand : .maskShift
        mouseMonitor.configure(enabled: enabled, finderFrontmost: NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder",
                               modifierMenu: modifierMenu, middleClick: middleClick, modifier: modifier, busy: busyMenu)
    }
    private func installMonitor() {
        mouseMonitor.stop()
        updateMonitorConfiguration()
        guard enabled, modifierMenu || middleClick else { monitorStatus = "备用入口已关闭"; return }
        monitorStatus = "正在启动备用右键入口…"
        mouseMonitor.start()
    }
}
