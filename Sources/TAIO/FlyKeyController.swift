import AppKit
import ApplicationServices
import SwiftUI

struct ShortcutEntry: Identifiable, Hashable, @unchecked Sendable {
    let id: String
    let group: String
    let title: String
    let shortcut: String
    let element: AXUIElement?

    static func == (lhs: ShortcutEntry, rhs: ShortcutEntry) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct CustomShortcutEntry: Identifiable, Codable, Equatable {
    let id: UUID
    let appBundleIdentifier: String
    let appName: String
    var group: String
    var title: String
    var shortcut: String
}

@MainActor
final class FlyKeyController: ObservableObject {
    @Published var isEnabled = UserDefaults.standard.object(forKey: "TAIO.FlyKey.enabled") as? Bool ?? false {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: "TAIO.FlyKey.enabled")
            isEnabled ? startMonitoring() : stopMonitoring()
        }
    }
    @Published private(set) var entries: [ShortcutEntry] = []
    @Published private(set) var customEntries: [CustomShortcutEntry] = []
    @Published private(set) var currentApplicationName = "系统"
    @Published var errorMessage: String?
    @Published private(set) var isPanelVisible = false

    private var globalMonitor: Any?
    private var localMonitor: Any?
    @Published private(set) var menuNotice: String?
    @Published private(set) var readingMenu = false
    private var gesture = CommandTapGesture()
    private var targetPID: pid_t?
    private var loadTask: Task<Void, Never>?
    private var activationObserver: NSObjectProtocol?
    private var request = UUID()
    private var panelController: ShortcutPalettePanelController?
    private let customEntriesKey = "TAIO.FlyKey.customEntries"

    init() {
        if let data = UserDefaults.standard.data(forKey: customEntriesKey),
           let saved = try? JSONDecoder().decode([CustomShortcutEntry].self, from: data) {
            customEntries = saved
        }
        if isEnabled { startMonitoring() }
    }

    deinit {
        loadTask?.cancel()
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    }

    func startMonitoring() {
        guard globalMonitor == nil, localMonitor == nil else { return }
        let handler: (NSEvent) -> Void = { [weak self] event in
            Task { @MainActor in self?.handleFlagsChanged(event) }
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: handler)
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            handler(event)
            return event
        }
        if globalMonitor == nil && localMonitor == nil {
            errorMessage = "无法监听修饰键。请在权限管理中授权输入监控或辅助功能。"
        }
    }

    func stopMonitoring() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        gesture = CommandTapGesture()
        hidePalette()
    }

    func togglePalette() {
        isPanelVisible ? hidePalette() : showPalette()
    }

    func showPalette() {
        guard !isPanelVisible else { return }
        let running = NSWorkspace.shared.frontmostApplication
        let pid = running?.processIdentifier
        targetPID = pid
        let appName = running?.localizedName ?? "系统"
        currentApplicationName = appName
        let fallback = customEntries.filter { $0.appBundleIdentifier == running?.bundleIdentifier }.map {
            ShortcutEntry(id: "custom:\($0.id)", group: $0.group, title: $0.title, shortcut: $0.shortcut, element: nil)
        }
        entries = fallback
        menuNotice = nil
        errorMessage = nil
        if panelController == nil { panelController = ShortcutPalettePanelController(controller: self) }
        isPanelVisible = true
        panelController?.show()
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isPanelVisible, self.targetPID != NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
                self.hidePalette()
            }
        }
        guard let pid, AXIsProcessTrusted() else {
            menuNotice = "请在权限管理中允许辅助功能。"
            return
        }
        request = UUID()
        let token = request
        readingMenu = true
        loadTask = Task { [weak self] in
            let menu = try? await BackgroundWork.run { FlyKeyMenuReader().readMenuShortcuts(pid: pid, appName: appName) }
            guard let self, self.request == token, !Task.isCancelled else { return }
            self.readingMenu = false
            self.loadTask = nil
            guard self.isPanelVisible, self.targetPID == pid,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
            self.entries = fallback + (menu ?? [])
            if menu?.isEmpty != false { self.menuNotice = "应用没有提供可读取的菜单快捷键。" }
        }
    }

    func hidePalette() {
        request = UUID()
        loadTask?.cancel(); loadTask = nil
        readingMenu = false
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
        panelController?.hide()
        isPanelVisible = false
        // Keep the last list for the explorer without retaining remote AX objects.
        entries = entries.map { ShortcutEntry(id: $0.id, group: $0.group, title: $0.title, shortcut: $0.shortcut, element: nil) }
    }

    func execute(_ entry: ShortcutEntry) {
        guard isPanelVisible, let pid = targetPID, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              (entries + Self.systemShortcuts).contains(where: { $0.id == entry.id }) else {
            errorMessage = "前台应用已切换，请在目标应用重新呼出 FlyKey。"
            return
        }
        hidePalette()
        if let element = entry.element {
            var owner: pid_t = 0
            guard AXUIElementGetPid(element, &owner) == .success, owner == pid else { return }
            AXUIElementSetMessagingTimeout(element, 0.2)
            if AXUIElementPerformAction(element, kAXPressAction as CFString) != .success {
                errorMessage = "无法执行该菜单项，请重新读取菜单。"
            }
        } else if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  !KeyboardShortcutSimulator.send(entry.shortcut) {
            errorMessage = "无法模拟快捷键 \(entry.shortcut)。请检查格式或改用菜单项。"
        }
    }

    func addCustomShortcut(appBundleIdentifier: String, appName: String, group: String, title: String, shortcut: String) {
        let item = CustomShortcutEntry(
            id: UUID(),
            appBundleIdentifier: appBundleIdentifier,
            appName: appName,
            group: group.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? appName : group,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            shortcut: shortcut.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        guard !item.title.isEmpty, !item.shortcut.isEmpty else { return }
        customEntries.append(item)
        saveCustomEntries()
    }

    func removeCustomShortcut(_ item: CustomShortcutEntry) {
        customEntries.removeAll { $0.id == item.id }
        saveCustomEntries()
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control, .shift, .option, .function])
        let count = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
        if gesture.receive(flags, at: event.timestamp, keyCount: count) { togglePalette() }
    }

    private func saveCustomEntries() {
        if let data = try? JSONEncoder().encode(customEntries) {
            UserDefaults.standard.set(data, forKey: customEntriesKey)
        }
    }

    static let systemShortcuts: [ShortcutEntry] = [
        ShortcutEntry(id: "system:spotlight", group: "系统", title: "聚焦搜索", shortcut: "⌘ Space", element: nil),
        ShortcutEntry(id: "system:switcher", group: "系统", title: "切换应用", shortcut: "⌘ ⇥", element: nil),
        ShortcutEntry(id: "system:lock", group: "系统", title: "锁定屏幕", shortcut: "⌃⌘Q", element: nil),
        ShortcutEntry(id: "system:screenshot", group: "系统", title: "截图工具", shortcut: "⇧⌘5", element: nil),
        ShortcutEntry(id: "system:fullscreen", group: "系统", title: "区域截图", shortcut: "⇧⌘4", element: nil),
        ShortcutEntry(id: "system:emoji", group: "系统", title: "表情与符号", shortcut: "⌃⌘Space", element: nil),
        ShortcutEntry(id: "system:forcequit", group: "系统", title: "强制退出", shortcut: "⌥⌘Esc", element: nil),
        ShortcutEntry(id: "system:minimize", group: "系统", title: "最小化窗口", shortcut: "⌘M", element: nil),
        ShortcutEntry(id: "system:hide", group: "系统", title: "隐藏当前 App", shortcut: "⌘H", element: nil),
        ShortcutEntry(id: "system:back", group: "切换", title: "反向切换应用", shortcut: "⇧⌘⇥", element: nil),
        ShortcutEntry(id: "system:window", group: "切换", title: "切换同一应用的窗口", shortcut: "⌘`", element: nil),
        ShortcutEntry(id: "system:full", group: "窗口", title: "进入或退出全屏", shortcut: "⌃⌘F", element: nil),
        ShortcutEntry(id: "system:other", group: "窗口", title: "隐藏其他应用", shortcut: "⌥⌘H", element: nil),
        ShortcutEntry(id: "system:screen", group: "截图", title: "截取整个屏幕", shortcut: "⇧⌘3", element: nil),
        ShortcutEntry(id: "system:clip", group: "截图", title: "复制选区截图", shortcut: "⌃⇧⌘4", element: nil),
        ShortcutEntry(id: "system:paste", group: "编辑", title: "粘贴并匹配样式", shortcut: "⌥⇧⌘V", element: nil),
        ShortcutEntry(id: "system:spaceleft", group: "桌面", title: "上一个桌面", shortcut: "⌃←", element: nil),
        ShortcutEntry(id: "system:spaceright", group: "桌面", title: "下一个桌面", shortcut: "⌃→", element: nil),
        ShortcutEntry(id: "system:mc", group: "桌面", title: "调度中心", shortcut: "⌃↑", element: nil),
        ShortcutEntry(id: "system:expose", group: "桌面", title: "应用窗口", shortcut: "⌃↓", element: nil),
        ShortcutEntry(id: "system:quit", group: "系统", title: "退出当前 App", shortcut: "⌘Q", element: nil)
    ]
}

enum KeyboardShortcutSimulator {
    static func parse(_ shortcut: String) -> (CGEventFlags, CGKeyCode)? {
        var flags: CGEventFlags = []
        var key = ""
        for character in shortcut {
            switch character {
            case "⌘": flags.insert(.maskCommand)
            case "⌃": flags.insert(.maskControl)
            case "⌥": flags.insert(.maskAlternate)
            case "⇧": flags.insert(.maskShift)
            default:
                if !character.isWhitespace { key += String(character).lowercased() }
            }
        }
        guard let code = keyCode(for: key) else { return nil }
        return (flags, code)
    }

    static func send(_ shortcut: String) -> Bool {
        guard let (flags, keyCode) = parse(shortcut) else { return false }
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false) else { return false }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    private static let map: [String: CGKeyCode] = [
            "`": 50,
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
            "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
            "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25,
            "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33,
            "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42,
            ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "return": 36, "enter": 36, "esc": 53, "space": 49, "↩": 36, "⇥": 48, "⌫": 51, "⎋": 53,
            "←": 123, "→": 124, "↓": 125, "↑": 126
        ]
    static let printable = Dictionary(uniqueKeysWithValues: map.filter { $0.key.count == 1 && $0.value <= 50 && $0.key.utf8.count == 1 }.map { (Int($0.value), $0.key.uppercased()) })
    private static func keyCode(for key: String) -> CGKeyCode? {
        if let code = map[key] { return code }
        if let special = FlyKeyName.virtual.first(where: { $0.value.lowercased() == key }) { return CGKeyCode(special.key) }
        if key.first == "f", let n = Int(key.dropFirst()), n > 0, n <= FlyKeyName.functions.count { return CGKeyCode(FlyKeyName.functions[n - 1]) }
        return nil
    }
}

private final class ShortcutPalettePanelController: NSObject, NSWindowDelegate {
    weak var controller: FlyKeyController?
    private var panel: NSPanel?

    init(controller: FlyKeyController) {
        self.controller = controller
    }

    func show() {
        guard let controller else { return }
        if panel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 760, height: 520),
                styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.standardWindowButton(.closeButton)?.isHidden = true
            panel.isMovableByWindowBackground = true
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            panel.contentView = NSHostingView(rootView: ShortcutPaletteView(controller: controller))
            self.panel = panel
        }
        panel?.center()
        panel?.makeKeyAndOrderFront(nil)
    }

    func hide() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    func windowWillClose(_ notification: Notification) {
        controller?.hidePalette()
    }
}

struct ShortcutPaletteView: View {
    @ObservedObject var controller: FlyKeyController
    @State private var search = ""
    @State private var selection: String?
    var body: some View {
        VStack(spacing: 0) {
            QuickSearchHeader(symbol: "keyboard", prompt: "搜索快捷键", query: $search, close: controller.hidePalette) {
                if controller.readingMenu { ProgressView().controlSize(.small) }
                Text("双击执行 · Esc 关闭").font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: 220, alignment: .trailing)
            }
            Divider()

            FlyKeyColumns(controller: controller, search: search, interactive: true, selected: $selection)
        }
        .frame(minWidth: 680, minHeight: 460)
        .onSubmit {
            let candidates = (controller.entries + FlyKeyController.systemShortcuts)
                .filter { FlyKeyColumns.matches($0, query: search) }
            if let entry = candidates.first(where: { $0.id == selection }) { controller.execute(entry) }
            else if candidates.count == 1, !controller.readingMenu, !search.isEmpty,
                    let only = candidates.first { controller.execute(only) }
        }
        .onExitCommand { controller.hidePalette() }
    }
}

struct ShortcutExplorerView: View {
    @EnvironmentObject private var controller: FlyKeyController
    @EnvironmentObject private var permissions: PermissionCenter
    @State private var search = ""
    @State private var selection: String?
    @State private var showCustomEditor = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Toggle("双击 ⌘ 呼出 FlyKey", isOn: $controller.isEnabled).toggleStyle(.switch)
                Spacer()
                if controller.isEnabled {
                    Text(controller.currentApplicationName).lineLimit(1).foregroundStyle(.secondary)
                }
                Button("查看 TAIO 快捷键") { controller.showPalette() }
            }.padding(.horizontal, ToolStyle.inset).padding(.vertical, 12)
            Divider()
            if !controller.isEnabled {
                ToolEmptyState(title: "FlyKey 尚未启用", symbol: "keyboard",
                               message: "启用后切到要使用的应用，轻按两次 ⌘ 查看它的菜单快捷键。") {
                    Button("启用 FlyKey") { controller.isEnabled = true }.buttonStyle(.borderedProminent)
                }
            } else {
                PermissionInlineBanner(permission: .accessibility, title: "读取应用菜单需要辅助功能权限",
                                       detail: "授权后，双击 ⌘ 可显示目标应用的菜单和快捷键。")
                FlyKeyColumns(controller: controller, search: search, interactive: false, selected: $selection)
                    .searchable(text: $search, placement: .toolbar, prompt: "搜索快捷键")
            }
        }
        .navigationTitle(AppSection.shortcuts.title)
        .toolbar {
            if controller.isEnabled {
                Button { showCustomEditor = true } label: { Label("添加自定义", systemImage: "plus") }
            }
        }
        .sheet(isPresented: $showCustomEditor) {
            CustomShortcutEditorView()
                .environmentObject(controller)
                .frame(width: 480, height: 330)
        }
        .alert("FlyKey", isPresented: Binding(get: { controller.errorMessage != nil }, set: { if !$0 { controller.errorMessage = nil } })) {
            Button("好") { controller.errorMessage = nil }
        } message: { Text(controller.errorMessage ?? "") }
    }
}

private struct CustomShortcutEditorView: View {
    @EnvironmentObject private var controller: FlyKeyController
    @Environment(\.dismiss) private var dismiss
    @State private var appBundleIdentifier = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
    @State private var appName = NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
    @State private var group = ""
    @State private var title = ""
    @State private var shortcut = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField("App 名称", text: $appName)
                TextField("Bundle ID", text: $appBundleIdentifier)
                    .font(.system(.body, design: .monospaced))
                TextField("菜单分组", text: $group)
                TextField("快捷键名称", text: $title)
                TextField("快捷键，例如 ⇧⌘K", text: $shortcut)
                Text("支持的修饰键：⌘ Command、⇧ Shift、⌥ Option、⌃ Control。执行时 TAIO 会发送对应组合键。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .toolForm()
            .navigationTitle("添加自定义快捷键")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        controller.addCustomShortcut(
                            appBundleIdentifier: appBundleIdentifier,
                            appName: appName,
                            group: group,
                            title: title,
                            shortcut: shortcut
                        )
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || shortcut.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
