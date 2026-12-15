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
    @Published private(set) var monitorStatus = L10n.tr("not.started")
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
        return FinderMenuConfiguration(token: token, roots: Array(Set(roots)).sorted(), directories: tools.commonDirectories.map { .init(id: $0.id.uuidString, name: $0.name, path: $0.path) }, language: L10n.current.language)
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
        operationStatus = L10n.tr("checking.finder.control.permission")
        Task {
            defer { busyMenu = false }
            do {
                try await BackgroundWork.run { try FinderContextReader.authorizeFinder() }
                operationStatus = L10n.tr("taio.can.control.finder")
            } catch { operationStatus = error.localizedDescription }
        }
    }
    func cancel() { task?.cancel(); operationStatus = L10n.tr("cancelling.completed.files.kept") }
    func handleURL(_ url: URL) {
        do { execute(try FinderMenuRequest.decode(url, token: token)) }
        catch { errorMessage = L10n.tr("invalid.or.expired.request.reopen.the.finder.context") }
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
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { errorMessage = L10n.tr("terminal.not.found"); return }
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
            panel.nameFieldStringValue = (selected.count == 1 ? selected[0].lastPathComponent : L10n.tr("archive")) + (tar ? ".tar.gz" : ".zip")
            panel.prompt = L10n.tr("compress")
            panel.message = L10n.tr("compress.selection.cloud.files.download.first.existing.files")
            guard panel.runModal() == .OK, let destination = panel.url else { return }
            try? access.remember(destination.deletingLastPathComponent())
            perform(label: L10n.tr("reading.and.compressing"), path: destination.path) {
                [try await FinderArchive.create(items: selected, destination: destination, tarGzip: tar)]
            }
        case "newFile":
            guard let template = tools.allTemplates.first(where: { $0.id == request.parameter }) else { return }
            perform(label: L10n.tr("creating.file"), path: directory.path) {
                if let url = template.customURL { try await FinderFileOperations.prepareCloudRead(url) }
                return [try FinderFileOperations.createInDirectory(directory, fileName: template.fileName, contents: template.contents ?? Data(), template: template.customURL)]
            }
        case "sendCopy", "sendMove":
            guard !selected.isEmpty, let entry = tools.commonDirectories.first(where: { $0.id.uuidString == request.parameter }) else { return }
            let move = request.action == "sendMove"
            transfer(selected, to: entry.url, move: move, fromPanel: false)
        default: break
        }
    }

    func transferSelection(to destination: URL, move: Bool) {
        transfer(tools.items, to: destination, move: move, fromPanel: true)
    }

    private func transfer(_ sources: [URL], to destination: URL, move: Bool, fromPanel: Bool) {
        guard !sources.isEmpty else { return }
        perform(label: move ? L10n.tr("moving.files") : L10n.tr("copying.files"), path: destination.path,
                onSuccess: { [weak self] result in
            if !fromPanel { NSWorkspace.shared.activateFileViewerSelecting(result) }
            else if move && self?.tools.items == sources { self?.tools.items = []; self?.tools.hashes = [] }
        }) {
            var completed: [URL] = []
            for source in sources {
                try Task.checkCancellation()
                if !move { try await FinderFileOperations.prepareCloudRead(source) }
                completed.append(try FinderFileOperations.transfer(source: source, to: destination, move: move))
            }
            return completed
        }
    }

    private func perform(label: String, path: String,
                         onSuccess: @escaping ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) },
                         operation: @escaping @Sendable () async throws -> [URL]) {
        guard !isWorking else { errorMessage = L10n.tr("wait.for.the.current.operation.or.cancel.it"); return }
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
                operationStatus = L10n.tr("completed", "\(result.count)")
                onSuccess(result)
            } catch is CancellationError {
                operationStatus = L10n.tr("cancelled.completed.files.kept")
            } catch {
                errorMessage = FinderFileOperations.explain(error, path: path)
                operationStatus = L10n.tr("partially.complete.finished.items.kept.no.files.overwritten")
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
            operationStatus = visible ? L10n.tr("finder.shows.hidden.files") : L10n.tr("finder.hides.hidden.files")
            return
        }
        guard AXIsProcessTrusted(), let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else {
            errorMessage = L10n.tr("instant.switching.needs.accessibility.alternatively.press.in.finder")
            return
        }
        finder.activate()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" else {
                self?.errorMessage = L10n.tr("activate.finder.and.retry"); return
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
            self?.operationStatus = after == visible ? (visible ? L10n.tr("hidden.files.shown") : L10n.tr("hidden.files.hidden")) : L10n.tr("request.sent.check.finder")
        }
    }
    private func showCloudMenu(at point: CGPoint) {
        guard !busyMenu else { return }; busyMenu = true
        operationStatus = L10n.tr("reading.finder.selection")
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
                let settings = menu.addItem(withTitle: L10n.tr("open.context.menu.settings"), action: #selector(openMenuSettings), keyEquivalent: "")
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
        guard enabled, modifierMenu || middleClick else { monitorStatus = L10n.tr("fallback.disabled"); return }
        monitorStatus = L10n.tr("starting.fallback.menu")
        mouseMonitor.start()
    }
}
