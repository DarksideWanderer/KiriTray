import AppKit
import ApplicationServices
import SwiftUI
import Darwin
import Carbon

private func iTabValue(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value
}

// AXWindowNumber is not exposed by every application. Resolve the system bridge
// dynamically; desktop-only mode fails closed if neither method is available.
enum ITabWindowID {
    typealias Function = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    static let function: Function? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(symbol, to: Function.self)
    }()
    static func get(_ element: AXUIElement) -> CGWindowID? {
        if let id = iTabValue(element, "AXWindowNumber") as? NSNumber, id.uint32Value != kCGNullWindowID {
            return id.uint32Value
        }
        var id: CGWindowID = 0
        guard function?(element, &id) == .success, id != 0 else { return nil }
        return id
    }
}

struct ITabWindow {
    let id: String
    let pid: pid_t
    let app: String
    let title: String
    let number: CGWindowID?
    let element: AXUIElement?
}

// All accessibility IPC runs on a serial worker, never in the keyboard event tap.
final class ITabScanner: @unchecked Sendable {
    private var previous: [ITabWindow] = []
    func reset() { previous.removeAll() }
    func scan(only pid: pid_t? = nil, excluding host: pid_t = getpid()) -> [ITabWindow] {
        var result: [ITabWindow] = []
        let apps: [NSRunningApplication]
        if let pid { apps = NSRunningApplication(processIdentifier: pid).map { [$0] } ?? [] }
        else { apps = NSWorkspace.shared.runningApplications }
        for app in apps where app.activationPolicy == .regular && !app.isTerminated && app.processIdentifier != getpid() && app.processIdentifier != host {
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 0.08)
            guard let windows = iTabValue(root, kAXWindowsAttribute) as? [AXUIElement] else { continue }
            var entries: [SwitchableWindows.Entry] = []
            for element in windows {
                AXUIElementSetMessagingTimeout(element, 0.08)
                guard (iTabValue(element, kAXRoleAttribute) as? String) == kAXWindowRole,
                      let subrole = iTabValue(element, kAXSubroleAttribute) as? String,
                      [kAXStandardWindowSubrole, kAXDialogSubrole].contains(subrole) else { continue }
                let number = ITabWindowID.get(element)
                let old = previous.first { $0.pid == app.processIdentifier && (number != nil ? $0.number == number : ($0.element.map { CFEqual($0, element) } ?? false)) }
                let id = old?.id ?? UUID().uuidString
                let window = ITabWindow(id: id, pid: app.processIdentifier,
                    app: app.localizedName ?? L10n.tr("apps"), title: (iTabValue(element, kAXTitleAttribute) as? String).flatMap { $0.isEmpty ? nil : $0 } ?? L10n.tr("untitled.window"),
                    number: number, element: element)
                entries.append((window, subrole == kAXDialogSubrole))
            }
            result.append(contentsOf: SwitchableWindows.forApplication(entries))
        }
        previous = result
        return result
    }
    func focused() -> (pid_t?, AXUIElement?) {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.08)
        guard let value = iTabValue(system, kAXFocusedApplicationAttribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return (nil, nil) }
        let root = unsafeBitCast(value, to: AXUIElement.self)
        var pid: pid_t = 0
        guard AXUIElementGetPid(root, &pid) == .success else { return (nil, nil) }
        guard pid != getpid() else { return (pid, nil) }
        AXUIElementSetMessagingTimeout(root, 0.08)
        guard let window = iTabValue(root, kAXFocusedWindowAttribute) ?? iTabValue(root, kAXMainWindowAttribute), CFGetTypeID(window) == AXUIElementGetTypeID() else { return (pid, nil) }
        return (pid, unsafeBitCast(window, to: AXUIElement.self))
    }
}

private final class ITabPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class ITabController: ObservableObject {
    @Published var enabled = UserDefaults.standard.object(forKey: "TAIO.iTab.enabled") as? Bool ?? true {
        didSet {
            guard enabled != oldValue else { return }
            save()
            updateMonitoring()
        }
    }
    @Published var currentDesktop = UserDefaults.standard.object(forKey: "TAIO.iTab.desktop") as? Bool ?? true { didSet { save(); cancel() } }
    @Published var byApplication = UserDefaults.standard.bool(forKey: "TAIO.iTab.apps") { didSet { save(); cancel() } }
    @Published var recentFirst = UserDefaults.standard.object(forKey: "TAIO.iTab.recent") as? Bool ?? true { didSet { save(); cancel() } }
    @Published private(set) var status = L10n.tr("starting")
    @Published private(set) var candidates: [ITabCandidate] = []
    @Published private(set) var selected = 0
    @Published private(set) var windowCount = 0
    @Published var previewsEnabled = UserDefaults.standard.object(forKey: "TAIO.iTab.previews") as? Bool ?? true {
        didSet { UserDefaults.standard.set(previewsEnabled, forKey: "TAIO.iTab.previews") }
    }
    private var presentationTask: Task<Void, Never>?
    @Published private(set) var visible = false
    private var inventory: [ITabWindow] = []
    private var sessionWindows: [String: ITabWindow] = [:]
    private var history: [String] = []
    private var currentID: String?
    private var currentPID: pid_t?
    private var hotkeys: [EventHotKeyRef] = []
    private var hotkeyHandler: EventHandlerRef?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var shortcutInstallAttempted = false
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var panel: NSPanel?
    private var activationTask: Task<Void, Never>?
    private let activationQueue = DispatchQueue(label: "TAIO.iTab.activation", qos: .userInitiated)
    private var gesture = false
    private var scanning = false
    private var ticks = 0
    private var focusObservation: WindowFocusObservation?
    private var focusChange: Task<Void, Never>?
    private var needsFullRefresh = false
    private var sessionGeneration = 0
    private let queue = DispatchQueue(label: "TAIO.iTab.accessibility", qos: .userInitiated)
    private let scanner = ITabScanner()

    init() {
        updateMonitoring()
    }

    private func updateMonitoring() {
        install()
        guard enabled else {
            timer?.invalidate()
            timer = nil
            focusChange?.cancel(); focusChange = nil
            focusObservation = nil
            needsFullRefresh = false
            let center = NSWorkspace.shared.notificationCenter
            observers.forEach { center.removeObserver($0) }
            observers.removeAll()
            cancel()
            inventory.removeAll()
            candidates.removeAll()
            history.removeAll()
            windowCount = 0
            currentID = nil
            currentPID = nil
            queue.async { [scanner] in scanner.reset() }
            return
        }
        guard timer == nil else { return }
        ticks = 0
        refresh(full: true)
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.enabled else { return }
                if !self.shortcutInstallAttempted { self.install() }
                self.ticks += 1
                let observed = self.focusObservation != nil
                if !observed || self.ticks % 3 == 0 || self.needsFullRefresh {
                    self.refresh(full: self.ticks % (observed ? 15 : 6) == 0)
                }
            }
        }
        timer?.tolerance = 0.2
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didLaunchApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.focusChanged(full: name == NSWorkspace.didLaunchApplicationNotification) }
            })
        }
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.cancel(); self?.refresh(full: true) }
            })
        }
    }
    private func save() {
        let d = UserDefaults.standard
        d.set(enabled, forKey: "TAIO.iTab.enabled"); d.set(currentDesktop, forKey: "TAIO.iTab.desktop")
        d.set(byApplication, forKey: "TAIO.iTab.apps"); d.set(recentFirst, forKey: "TAIO.iTab.recent")
    }
    func retry() { cancel(); uninstallShortcuts(); install(); refresh(full: true) }
    private func focusChanged(full: Bool) {
        guard enabled else { return }
        needsFullRefresh = needsFullRefresh || full
        focusChange?.cancel()
        focusChange = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
            self?.refresh(full: false)
        }
    }
    private func refresh(full requested: Bool) {
        guard enabled else { return }
        needsFullRefresh = needsFullRefresh || requested
        guard !scanning, !visible, AXIsProcessTrusted() else { return }
        let full = needsFullRefresh || inventory.isEmpty
        needsFullRefresh = false
        let observedPID = focusObservation?.pid
        scanning = true
        let generation = sessionGeneration
        // Self-process AX calls execute AppKit directly rather than through IPC.
        // Collect these on the main thread, and use NSWindow when activating them.
        let ownWindows: [ITabWindow]? = full ? (iTabValue(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute) as? [AXUIElement] ?? []).compactMap { element in
            guard let number = ITabWindowID.get(element),
                  let window = NSApp.windows.first(where: { $0.windowNumber == Int(number) }),
                  !(window is NSPanel), window.level == .normal else { return nil }
            return ITabWindow(id: "self:\(number)", pid: getpid(), app: AppIdentity.name, title: window.title, number: number, element: element)
        } : nil
        Task { [weak self] in
            guard let self else { return }
            let snapshot: [WindowInventory]?
            do {
                if full { snapshot = try await AXWorker.read(.tab(getpid())) }
                else { snapshot = nil }
            } catch {
                self.scanning = false
                if self.enabled && self.sessionGeneration == generation {
                    self.status = error.localizedDescription
                    self.needsFullRefresh = true
                }
                return
            }
            self.finishRefresh(full: full, snapshot: snapshot, ownWindows: ownWindows,
                               observedPID: observedPID, generation: generation)
        }
    }

    private func finishRefresh(full: Bool, snapshot: [WindowInventory]?, ownWindows: [ITabWindow]?,
                               observedPID: pid_t?, generation: Int) {
        guard enabled, !visible, generation == sessionGeneration else { scanning = false; return }
        queue.async { [weak self, scanner] in
            let windows = full ? (snapshot?.map(\.window) ?? scanner.scan()) : nil
            let focus = scanner.focused()
            let focusNumber = focus.1.flatMap(ITabWindowID.get)
            var observation: WindowFocusObservation?
            if let pid = focus.0, pid != observedPID {
                observation = WindowFocusObservation(pid: pid) { [weak self] full in
                    Task { @MainActor in self?.focusChanged(full: full) }
                }
            }
            let newObservation = observation
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scanning = false
                guard self.enabled, !self.visible, self.sessionGeneration == generation else { return }
                if self.focusObservation?.pid != focus.0 {
                    self.focusObservation = newObservation
                    newObservation?.attach()
                }
                if let windows { self.inventory = windows + (ownWindows ?? []); if self.windowCount != self.inventory.count { self.windowCount = self.inventory.count } }
                let previousID = self.currentID
                let previousPID = self.currentPID
                self.currentPID = focus.0
                self.currentID = self.inventory.first { window in
                    window.pid == focus.0 && (focusNumber != nil ? window.number == focusNumber : focus.1.flatMap { focused in window.element.map { CFEqual($0, focused) } } == true)
                }?.id
                if focus.0 == getpid(), let window = NSApp.keyWindow ?? NSApp.mainWindow {
                    self.currentID = self.inventory.first { $0.pid == getpid() && $0.number == CGWindowID(window.windowNumber) }?.id
                }
                if !full, self.currentID == nil, focusNumber != nil { self.needsFullRefresh = true }
                if self.needsFullRefresh { self.focusChanged(full: true) }
                if self.currentID == nil, focus.0 == previousPID { self.currentID = previousID }
                if let id = self.currentID, self.history.first != id { self.history = ITabPolicy.record(id, in: self.history) }
                if full { let ids = Set(self.inventory.map(\.id)); self.history.removeAll { !ids.contains($0) } }
            }
        }
    }
    private func uninstallShortcuts() {
        hotkeys.forEach { UnregisterEventHotKey($0) }; hotkeys.removeAll()
        if let hotkeyHandler { RemoveEventHandler(hotkeyHandler) }; hotkeyHandler = nil
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }; globalMonitor = nil
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }; localMonitor = nil
        shortcutInstallAttempted = false
    }
    private func install() {
        guard enabled else { uninstallShortcuts(); status = L10n.tr("disabled"); return }
        guard !shortcutInstallAttempted else { return }
        shortcutInstallAttempted = true
        // Reserve only the two shortcuts with the system hotkey API. Ordinary
        // keyboard events never enter a mutable, main-thread CGEventTap.
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, pointer in
            guard let event, let pointer else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == 0x54495442 else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<ITabController>.fromOpaque(pointer).takeUnretainedValue()
            Task { @MainActor in
                guard owner.enabled else { return }
                owner.gesture = true
                owner.step(reverse: id.id == 2)
                // A quick Option release can precede delivery of the queued
                // hotkey callback. Read current state without synthesizing keys.
                if owner.gesture, !NSEvent.modifierFlags.contains(.option) {
                    owner.gesture = false; owner.commit()
                }
            }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &hotkeyHandler)
        guard result == noErr else { status = L10n.tr("cannot.register.switch.shortcut", "\(result)"); return }
        for (index, modifiers) in [UInt32(optionKey), UInt32(optionKey | shiftKey)].enumerated() {
            var reference: EventHotKeyRef?
            let code = RegisterEventHotKey(UInt32(kVK_Tab), modifiers,
                                          EventHotKeyID(signature: 0x54495442, id: UInt32(index + 1)),
                                          GetApplicationEventTarget(), 0, &reference)
            guard code == noErr, let reference else {
                uninstallShortcuts(); shortcutInstallAttempted = true
                status = L10n.tr("option.tab.unavailable.disable.conflicts.and.recheck", "\(code)")
                return
            }
            hotkeys.append(reference)
        }
        // Global NSEvent monitors are observation-only. They cannot suppress,
        // modify or re-post another application's keyboard input.
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.observeShortcutContext(event) }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            let consumed: Bool = MainActor.assumeIsolated {
                guard let self else { return false }
                self.observeShortcutContext(event)
                guard let action = ITabLocalKeyAction.action(for: event,
                                                             ownsFocus: self.visible && event.window === self.panel) else { return false }
                switch action {
                case .cancel: self.cancel()
                case .commit: self.commit()
                case .previous: self.step(reverse: true)
                case .next: self.step(reverse: false)
                }
                return true
            }
            return consumed ? nil : event
        }
        status = L10n.tr("option.tab.enabled")
    }
    private func observeShortcutContext(_ event: NSEvent) {
        guard enabled else { return }
        if event.type == .flagsChanged, gesture, !event.modifierFlags.contains(.option) {
            gesture = false; commit()
        } else if event.type == .leftMouseDown || event.type == .rightMouseDown {
            if !visible { activationTask?.cancel() }
            if visible, let panel, !panel.frame.contains(NSEvent.mouseLocation) { cancel() }
        }
    }
    func preview() { step(reverse: false) }
    private func step(reverse: Bool) {
        if visible { selected = ITabPolicy.next(selected, delta: reverse ? -1 : 1, count: candidates.count); return }
        sessionGeneration += 1
        let onScreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let ids = Set(onScreen.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
        let models = inventory.filter { NSRunningApplication(processIdentifier: $0.pid)?.isTerminated == false }.map {
            ITabCandidate(id: $0.id, pid: $0.pid, app: $0.app, title: $0.title, onDesktop: $0.number.map { ids.contains($0) } ?? false)
        }
        candidates = ITabPolicy.ordered(models, currentID: currentID, currentPID: currentPID,
            currentDesktop: currentDesktop, byApplication: byApplication, recentFirst: recentFirst, history: history)
        guard !candidates.isEmpty else { status = L10n.tr("no.windows.in.scope.retry.or.choose.all"); gesture = false; return }
        sessionWindows = Dictionary(inventory.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let hasCurrent = candidates.contains { byApplication ? $0.pid == currentPID : $0.id == currentID }
        selected = ITabPolicy.next(hasCurrent ? 0 : (reverse ? 0 : -1), delta: reverse ? -1 : 1, count: candidates.count)
        visible = true
        if gesture {
            // A quick press can commit without opening a panel or capturing.
            presentationTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(75)) } catch { return }
                guard let self, self.visible, self.gesture else { return }
                self.presentGrid()
            }
        } else { presentGrid() }
    }

    private func presentGrid() {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        else { cancel(); return }
        let bounds = screen.visibleFrame
        let layout = ITabLayout(count: candidates.count, visible: bounds.size)
        let frame = CGRect(x: (bounds.midX - layout.panel.width / 2).rounded(),
                           y: (bounds.midY - layout.panel.height / 2).rounded(),
                           width: layout.panel.width, height: layout.panel.height)
        let p = ITabPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .popUpMenu; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.contentView = NSHostingView(rootView: ITabPanelView(controller: self, layout: layout))
        panel = p
        p.orderFrontRegardless()
        p.makeKey()
    }

    func number(for candidate: ITabCandidate) -> CGWindowID? { sessionWindows[candidate.id]?.number }

    func choose(_ index: Int) { selected = index; commit() }
    func cancel() {
        activationTask?.cancel(); activationTask = nil
        presentationTask?.cancel(); presentationTask = nil
        gesture = false; visible = false
        panel?.orderOut(nil)
        panel?.contentView = nil // Break controller → panel → hosting view → controller.
        panel = nil
        sessionWindows.removeAll()
        if !candidates.isEmpty { candidates = [] }
        sessionGeneration += 1
    }
    private func commit() {
        guard visible, candidates.indices.contains(selected), let target = sessionWindows[candidates[selected].id] else { cancel(); return }
        activate(target, currentDesktopOnly: currentDesktop)
    }
    func activateWindow(number: CGWindowID, pid: pid_t, currentDesktopOnly: Bool) {
        cancel()
        guard WindowDesktopScope.allows(number, currentDesktopOnly: currentDesktopOnly, visibleIDs: WindowDesktopScope.visibleIDs()) else {
            status = L10n.tr("window.left.this.desktop.switch.cancelled"); return
        }
        let match = inventory.first(where: { $0.pid == pid && $0.number == number })
        if let target = match, target.element != nil {
            activate(target, currentDesktopOnly: currentDesktopOnly); return
        }
        // iDock remains usable when the iTab shortcut is disabled or its catalog
        // has not yet observed a newly created window. Resolve only this exact ID.
        guard AXIsProcessTrusted() else { status = L10n.tr("switching.requires.accessibility.access"); return }
        let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? L10n.tr("apps")
        if pid == getpid() {
            let root = AXUIElementCreateApplication(pid)
            guard let element = (iTabValue(root, kAXWindowsAttribute) as? [AXUIElement])?.first(where: { ITabWindowID.get($0) == number }) else {
                status = L10n.tr("window.closed"); return
            }
            activate(ITabWindow(id: "self:\(number)", pid: pid, app: name,
                                title: iTabValue(element, kAXTitleAttribute) as? String ?? L10n.tr("windows"), number: number, element: element), currentDesktopOnly: currentDesktopOnly)
            return
        }
        let worker = activationQueue
        let identity = match?.id ?? "resolved:\(pid):\(number)"
        activationTask = Task { [weak self] in
            let target: ITabWindow? = await withCheckedContinuation { continuation in
                worker.async {
                    let root = AXUIElementCreateApplication(pid)
                    AXUIElementSetMessagingTimeout(root, 0.1)
                    guard let element = (iTabValue(root, kAXWindowsAttribute) as? [AXUIElement])?.first(where: { ITabWindowID.get($0) == number }) else {
                        continuation.resume(returning: nil); return
                    }
                    continuation.resume(returning: ITabWindow(id: identity, pid: pid, app: name,
                        title: iTabValue(element, kAXTitleAttribute) as? String ?? L10n.tr("windows"), number: number, element: element))
                }
            }
            guard !Task.isCancelled, let self else { return }
            guard let target else { self.status = L10n.tr("window.closed.or.inaccessible"); return }
            self.activate(target, currentDesktopOnly: currentDesktopOnly)
        }
    }
    private func activate(_ target: ITabWindow, currentDesktopOnly: Bool) {
        guard target.element != nil else {
            if let number = target.number {
                activateWindow(number: number, pid: target.pid, currentDesktopOnly: currentDesktopOnly)
            } else { cancel() }
            return
        }
        cancel()
        guard WindowDesktopScope.allows(target.number, currentDesktopOnly: currentDesktopOnly, visibleIDs: WindowDesktopScope.visibleIDs()) else {
            status = L10n.tr("window.left.this.desktop.switch.cancelled"); return
        }
        guard let app = NSRunningApplication(processIdentifier: target.pid), !app.isTerminated else { status = L10n.tr("app.quit"); return }
        // Keep the window being left directly behind the new selection in MRU order.
        if let currentID { history = ITabPolicy.record(currentID, in: history) }
        history = ITabPolicy.record(target.id, in: history)
        currentID = target.id; currentPID = target.pid
        if target.pid == getpid() {
            guard let window = NSApp.windows.first(where: { $0.windowNumber == Int(target.number ?? 0) }) else {
                status = L10n.tr("window.closed.select.again.itabcontroller"); return
            }
            if currentDesktopOnly { window.makeMain(); window.makeKeyAndOrderFront(nil) }
            NSApp.unhide(nil)
            NSApp.activate(ignoringOtherApps: true)
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            status = L10n.tr("switched.to.taio")
            return
        }
        let worker = activationQueue
        activationTask = Task { [weak self] in
            for attempt in 0..<3 {
                guard !Task.isCancelled, !app.isTerminated else { return }
                guard WindowDesktopScope.allows(target.number, currentDesktopOnly: currentDesktopOnly, visibleIDs: WindowDesktopScope.visibleIDs()) else {
                    self?.status = L10n.tr("window.on.another.desktop.switch.cancelled"); return
                }
                if currentDesktopOnly {
                    // Select the exact local main window before application activation
                    // can restore another Space's main window.
                    let prepared = await withCheckedContinuation { continuation in
                        worker.async {
                            guard let element = target.element, WindowDesktopScope.allows(target.number, currentDesktopOnly: true, visibleIDs: WindowDesktopScope.visibleIDs()) else {
                                continuation.resume(returning: false); return
                            }
                            AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
                            _ = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
                            let root = AXUIElementCreateApplication(target.pid)
                            let main = iTabValue(root, kAXMainWindowAttribute)
                            let matches = main.map { value in
                                CFGetTypeID(value) == AXUIElementGetTypeID() && ITabWindowID.get(unsafeBitCast(value, to: AXUIElement.self)) == target.number
                            } == true
                            continuation.resume(returning: matches)
                        }
                    }
                    guard prepared, !Task.isCancelled else {
                        self?.status = L10n.tr("cannot.verify.window.on.this.desktop.app.activation"); return
                    }
                }
                app.unhide()
                app.activate(options: [])
                // Activation is asynchronous: set the exact main/focused window AFTER
                // the app has had a chance to restore its previous main window.
                do { try await Task.sleep(for: .milliseconds(attempt == 0 ? 60 : 140)) } catch { return }
                guard !Task.isCancelled else { return }
                let raised = await withCheckedContinuation { continuation in
                    worker.async {
                        guard let element = target.element, (iTabValue(element, kAXRoleAttribute) as? String) == kAXWindowRole else {
                            continuation.resume(returning: false); return
                        }
                        let root = AXUIElementCreateApplication(target.pid)
                        AXUIElementSetMessagingTimeout(root, 0.1)
                        AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                        AXUIElementSetAttributeValue(root, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                        AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
                        AXUIElementSetAttributeValue(root, kAXFocusedWindowAttribute as CFString, element)
                        continuation.resume(returning: AXUIElementPerformAction(element, kAXRaiseAction as CFString) == .success)
                    }
                }
                do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
                guard !Task.isCancelled else { return }
                let verified = await withCheckedContinuation { continuation in
                    worker.async {
                        guard let element = target.element else { continuation.resume(returning: false); return }
                        let focus = ITabScanner().focused()
                        let focused = focus.0 == target.pid && focus.1.map {
                            target.number != nil ? ITabWindowID.get($0) == target.number : CFEqual($0, element)
                        } == true
                        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
                        let normal = windows.filter { ($0[kCGWindowLayer as String] as? Int) == 0 }
                        let top = normal.first?[kCGWindowNumber as String] as? NSNumber
                        continuation.resume(returning: focused && (target.number == nil || top?.uint32Value == target.number))
                    }
                }
                if verified { self?.status = L10n.tr("brought.to.front", "\(target.app)"); return }
                if !raised, attempt == 2 { break }
            }
            self?.status = L10n.tr("cannot.verify.focus.check.for.dialogs.or.desktop")
        }
    }
}

private struct ITabPanelView: View {
    @ObservedObject var controller: ITabController
    let layout: ITabLayout
    var body: some View {
        ITabGrid(candidates: controller.candidates, selected: controller.selected, layout: layout,
                 allowsPreview: controller.previewsEnabled, number: controller.number, choose: controller.choose)
    }
}

struct ITabGrid: View {
    let candidates: [ITabCandidate]
    let selected: Int
    let layout: ITabLayout
    let allowsPreview: Bool
    let number: (ITabCandidate) -> CGWindowID?
    let choose: (Int) -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                if candidates.indices.contains(selected) {
                    Text(candidates[selected].app).font(.headline).lineLimit(1)
                    Spacer(minLength: 8)
                    Text("\(selected + 1) / \(candidates.count)").monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 5).frame(height: 20)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(layout.thumbnail.width + 8), spacing: 8),
                                     count: layout.columns), spacing: 8) {
                ForEach(Array(layout.indices(around: selected).clamped(to: candidates.indices)), id: \.self) { index in
                    let item = candidates[index]
                    WindowPreviewTile(title: item.title, app: item.app, pid: item.pid,
                                      number: number(item), size: layout.thumbnail, selected: index == selected,
                                      allowsPreview: allowsPreview) { choose(index) }
                        .accessibilityIdentifier("iTab.candidate.\(index)")
                        .accessibilityValue(index == selected ? L10n.tr("selected.itabcontroller") : "")
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(12)
        .frame(width: layout.panel.width, height: layout.panel.height)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.12)))
    }
}

struct ITabSettingsView: View {
    @EnvironmentObject private var controller: ITabController
    @EnvironmentObject private var permissions: PermissionCenter
    var body: some View {
        Form {
            Section(L10n.tr("shortcuts")) {
                Toggle(L10n.tr("enable.itab"), isOn: $controller.enabled)
                LabeledContent(L10n.tr("forward"), value: "⌥ Tab")
                LabeledContent(L10n.tr("backward"), value: "⌥ ⇧ Tab")
                Text(L10n.tr("hold.option.and.tap.tab.or.the.arrow"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L10n.tr("scope")) {
                Picker(L10n.tr("desktop"), selection: $controller.currentDesktop) {
                    Text(L10n.tr("current.desktop")).tag(true); Text(L10n.tr("all.desktops")).tag(false)
                }
                Picker(L10n.tr("switch.between"), selection: $controller.byApplication) {
                    Text(L10n.tr("windows.multiple.per.app")).tag(false)
                    Text(L10n.tr("apps.one.per.app")).tag(true)
                }
                Text(L10n.tr("current.desktop.includes.visible.windows.on.all.displays"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L10n.tr("candidate.order")) {
                Picker(L10n.tr("sort"), selection: $controller.recentFirst) {
                    Text(L10n.tr("most.recent.first")).tag(true); Text(L10n.tr("app.name.window.title")).tag(false)
                }
                Text(L10n.tr("tab.starts.at.the.next.window.recent.order"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L10n.tr("window.previews")) {
                Toggle(L10n.tr("show.selected.thumbnail"), isOn: $controller.previewsEnabled)
                Text(L10n.tr("captures.stills.only.while.open.no.continuous.recording"))
                    .font(.caption).foregroundStyle(.secondary)
                Button(L10n.tr("allow.screen.recording")) { Task { _ = await permissions.request(.screenRecording) } }
            }
            Section(L10n.tr("status.permissions")) {
                Text(controller.status)
                LabeledContent(L10n.tr("detected.windows"), value: "\(controller.windowCount)")
                HStack {
                    Button(L10n.tr("accessibility.access")) { permissions.openSettings(for: .accessibility) }
                    Button(L10n.tr("input.monitoring.access")) { permissions.openSettings(for: .inputMonitoring) }
                    Button(L10n.tr("recheck")) { controller.retry() }
                    Button(L10n.tr("preview.switcher")) { controller.preview() }.disabled(!controller.enabled || controller.windowCount == 0)
                }
                Text(L10n.tr("only.previews.require.screen.recording.secure.input.can"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.toolForm().navigationTitle(L10n.tr("itab.switcher"))
    }
}
