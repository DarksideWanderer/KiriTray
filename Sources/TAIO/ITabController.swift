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
        if let id = iTabValue(element, "AXWindowNumber") as? NSNumber { return id.uint32Value }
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
    let element: AXUIElement
}

// All accessibility IPC runs on a serial worker, never in the keyboard event tap.
final class ITabScanner: @unchecked Sendable {
    private var previous: [ITabWindow] = []
    func reset() { previous.removeAll() }
    func scan(only pid: pid_t? = nil) -> [ITabWindow] {
        var result: [ITabWindow] = []
        let apps: [NSRunningApplication]
        if let pid { apps = NSRunningApplication(processIdentifier: pid).map { [$0] } ?? [] }
        else { apps = NSWorkspace.shared.runningApplications }
        for app in apps where app.activationPolicy == .regular && !app.isTerminated && app.processIdentifier != getpid() {
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 0.08)
            guard let windows = iTabValue(root, kAXWindowsAttribute) as? [AXUIElement] else { continue }
            for element in windows {
                AXUIElementSetMessagingTimeout(element, 0.08)
                guard (iTabValue(element, kAXRoleAttribute) as? String) == kAXWindowRole,
                      let subrole = iTabValue(element, kAXSubroleAttribute) as? String,
                      [kAXStandardWindowSubrole, kAXDialogSubrole].contains(subrole) else { continue }
                let number = ITabWindowID.get(element)
                let old = previous.first { $0.pid == app.processIdentifier && (number != nil ? $0.number == number : CFEqual($0.element, element)) }
                let id = old?.id ?? UUID().uuidString
                result.append(ITabWindow(id: id, pid: app.processIdentifier,
                    app: app.localizedName ?? "应用", title: (iTabValue(element, kAXTitleAttribute) as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "未命名窗口",
                    number: number, element: element))
            }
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
    @Published private(set) var status = "正在启动…"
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
            return ITabWindow(id: "self:\(number)", pid: getpid(), app: "TAIO", title: window.title, number: number, element: element)
        } : nil
        queue.async { [weak self, scanner] in
            let windows = full ? scanner.scan() : nil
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
                    window.pid == focus.0 && (focusNumber != nil ? window.number == focusNumber : focus.1.map { CFEqual(window.element, $0) } == true)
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
        guard enabled else { uninstallShortcuts(); status = "已停用"; return }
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
        guard result == noErr else { status = "无法注册切换快捷键（\(result)）"; return }
        for (index, modifiers) in [UInt32(optionKey), UInt32(optionKey | shiftKey)].enumerated() {
            var reference: EventHotKeyRef?
            let code = RegisterEventHotKey(UInt32(kVK_Tab), modifiers,
                                          EventHotKeyID(signature: 0x54495442, id: UInt32(index + 1)),
                                          GetApplicationEventTarget(), 0, &reference)
            guard code == noErr, let reference else {
                uninstallShortcuts(); shortcutInstallAttempted = true
                status = "Option + Tab 被占用或系统拒绝注册（\(code)）；请关闭冲突快捷键后重新检测"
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
        status = "Option + Tab 已启用"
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
        guard !candidates.isEmpty else { status = "当前范围没有可切换窗口；请稍后重试或选择全部桌面"; gesture = false; return }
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
            status = "目标窗口已离开当前桌面，已取消切换"; return
        }
        if let target = inventory.first(where: { $0.pid == pid && $0.number == number }) {
            activate(target, currentDesktopOnly: currentDesktopOnly); return
        }
        // iDock remains usable when the iTab shortcut is disabled or its catalog
        // has not yet observed a newly created window. Resolve only this exact ID.
        guard AXIsProcessTrusted() else { status = "窗口切换需要辅助功能权限"; return }
        let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "应用"
        if pid == getpid() {
            let root = AXUIElementCreateApplication(pid)
            guard let element = (iTabValue(root, kAXWindowsAttribute) as? [AXUIElement])?.first(where: { ITabWindowID.get($0) == number }) else {
                status = "目标窗口已关闭"; return
            }
            activate(ITabWindow(id: "self:\(number)", pid: pid, app: name,
                                title: iTabValue(element, kAXTitleAttribute) as? String ?? "窗口", number: number, element: element), currentDesktopOnly: currentDesktopOnly)
            return
        }
        let worker = activationQueue
        activationTask = Task { [weak self] in
            let target: ITabWindow? = await withCheckedContinuation { continuation in
                worker.async {
                    let root = AXUIElementCreateApplication(pid)
                    AXUIElementSetMessagingTimeout(root, 0.1)
                    guard let element = (iTabValue(root, kAXWindowsAttribute) as? [AXUIElement])?.first(where: { ITabWindowID.get($0) == number }) else {
                        continuation.resume(returning: nil); return
                    }
                    continuation.resume(returning: ITabWindow(id: "resolved:\(pid):\(number)", pid: pid, app: name,
                        title: iTabValue(element, kAXTitleAttribute) as? String ?? "窗口", number: number, element: element))
                }
            }
            guard !Task.isCancelled, let self else { return }
            guard let target else { self.status = "目标窗口已关闭或无法访问"; return }
            self.activate(target, currentDesktopOnly: currentDesktopOnly)
        }
    }
    private func activate(_ target: ITabWindow, currentDesktopOnly: Bool) {
        cancel()
        guard WindowDesktopScope.allows(target.number, currentDesktopOnly: currentDesktopOnly, visibleIDs: WindowDesktopScope.visibleIDs()) else {
            status = "目标窗口已离开当前桌面，已取消切换"; return
        }
        guard let app = NSRunningApplication(processIdentifier: target.pid), !app.isTerminated else { status = "目标应用已退出"; return }
        // Keep the window being left directly behind the new selection in MRU order.
        if let currentID { history = ITabPolicy.record(currentID, in: history) }
        history = ITabPolicy.record(target.id, in: history)
        currentID = target.id; currentPID = target.pid
        if target.pid == getpid() {
            guard let window = NSApp.windows.first(where: { $0.windowNumber == Int(target.number ?? 0) }) else {
                status = "目标窗口已关闭，请重新选择"; return
            }
            if currentDesktopOnly { window.makeMain(); window.makeKeyAndOrderFront(nil) }
            NSApp.unhide(nil)
            NSApp.activate(ignoringOtherApps: true)
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            status = "已切换到 TAIO"
            return
        }
        let worker = activationQueue
        activationTask = Task { [weak self] in
            for attempt in 0..<3 {
                guard !Task.isCancelled, !app.isTerminated else { return }
                guard WindowDesktopScope.allows(target.number, currentDesktopOnly: currentDesktopOnly, visibleIDs: WindowDesktopScope.visibleIDs()) else {
                    self?.status = "目标窗口不在当前桌面，已取消切换"; return
                }
                if currentDesktopOnly {
                    // Select the exact local main window before application activation
                    // can restore another Space's main window.
                    let prepared = await withCheckedContinuation { continuation in
                        worker.async {
                            guard WindowDesktopScope.allows(target.number, currentDesktopOnly: true, visibleIDs: WindowDesktopScope.visibleIDs()) else {
                                continuation.resume(returning: false); return
                            }
                            AXUIElementSetAttributeValue(target.element, kAXMainAttribute as CFString, kCFBooleanTrue)
                            _ = AXUIElementPerformAction(target.element, kAXRaiseAction as CFString)
                            let root = AXUIElementCreateApplication(target.pid)
                            let main = iTabValue(root, kAXMainWindowAttribute)
                            let matches = main.map { value in
                                CFGetTypeID(value) == AXUIElementGetTypeID() && ITabWindowID.get(unsafeBitCast(value, to: AXUIElement.self)) == target.number
                            } == true
                            continuation.resume(returning: matches)
                        }
                    }
                    guard prepared, !Task.isCancelled else {
                        self?.status = "无法确认当前桌面的目标窗口，已停止应用级激活"; return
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
                        guard (iTabValue(target.element, kAXRoleAttribute) as? String) == kAXWindowRole else {
                            continuation.resume(returning: false); return
                        }
                        let root = AXUIElementCreateApplication(target.pid)
                        AXUIElementSetMessagingTimeout(root, 0.1)
                        AXUIElementSetAttributeValue(target.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                        AXUIElementSetAttributeValue(root, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                        AXUIElementSetAttributeValue(target.element, kAXMainAttribute as CFString, kCFBooleanTrue)
                        AXUIElementSetAttributeValue(root, kAXFocusedWindowAttribute as CFString, target.element)
                        continuation.resume(returning: AXUIElementPerformAction(target.element, kAXRaiseAction as CFString) == .success)
                    }
                }
                do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
                guard !Task.isCancelled else { return }
                let verified = await withCheckedContinuation { continuation in
                    worker.async {
                        let focus = ITabScanner().focused()
                        let focused = focus.0 == target.pid && focus.1.map {
                            target.number != nil ? ITabWindowID.get($0) == target.number : CFEqual($0, target.element)
                        } == true
                        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
                        let normal = windows.filter { ($0[kCGWindowLayer as String] as? Int) == 0 }
                        let top = normal.first?[kCGWindowNumber as String] as? NSNumber
                        continuation.resume(returning: focused && (target.number == nil || top?.uint32Value == target.number))
                    }
                }
                if verified { self?.status = "已切换并置顶 \(target.app)"; return }
                if !raised, attempt == 2 { break }
            }
            self?.status = "未能确认目标窗口已置顶，请重试；应用可能正在显示对话框或切换桌面"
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
                        .accessibilityValue(index == selected ? "已选中" : "")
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
            Section("快捷键") {
                Toggle("启用 iTab", isOn: $controller.enabled)
                LabeledContent("正向切换", value: "⌥ Tab")
                LabeledContent("逆向切换", value: "⌥ ⇧ Tab")
                Text("按住 Option 连按 Tab 选择，松开 Option 确认；Esc 取消，也可用左右方向键选择。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("切换范围") {
                Picker("桌面", selection: $controller.currentDesktop) {
                    Text("当前虚拟桌面").tag(true); Text("所有虚拟桌面").tag(false)
                }
                Picker("切换对象", selection: $controller.byApplication) {
                    Text("不同窗口（同一应用可出现多次）").tag(false)
                    Text("不同应用（每个应用一个候选）").tag(true)
                }
                Text("当前桌面包含各显示器上正在显示的桌面，不包含最小化或隐藏窗口；全部桌面包含这些窗口，切换时恢复。按应用模式选择该应用最近使用的窗口，无窗口应用不列入。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("候选顺序") {
                Picker("排序", selection: $controller.recentFirst) {
                    Text("最近使用优先").tag(true); Text("应用名称／窗口标题").tag(false)
                }
                Text("当前窗口作为起点，首次 Tab 选择下一项。最近使用模式会把刚离开的窗口放到下一候选，再按一次可来回切换；一次按键过程中列表顺序保持不变。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("窗口内容预览") {
                Toggle("显示所选窗口缩略图", isOn: $controller.previewsEnabled)
                Text("仅在面板打开时按需抓取静态快照，不持续录屏、不写入磁盘。快速切换时跳过中间窗口，缓存最多 32 张。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("授权屏幕录制…") { Task { _ = await permissions.request(.screenRecording) } }
            }
            Section("状态与权限") {
                Text(controller.status)
                LabeledContent("已识别窗口", value: "\(controller.windowCount)")
                HStack {
                    Button("辅助功能权限…") { permissions.openSettings(for: .accessibility) }
                    Button("输入监控权限…") { permissions.openSettings(for: .inputMonitoring) }
                    Button("重新检测") { controller.retry() }
                    Button("预览切换面板") { controller.preview() }.disabled(!controller.enabled || controller.windowCount == 0)
                }
                Text("窗口切换本身无需屏幕录制权限；内容预览需要。安全输入期间系统可能暂停全局快捷键。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.toolForm().navigationTitle("iTab 窗口切换")
    }
}
