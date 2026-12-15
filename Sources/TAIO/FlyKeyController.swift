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
    @Published private(set) var currentApplicationName = L10n.tr("apps")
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
            errorMessage = L10n.tr("cannot.monitor.modifiers.allow.input.monitoring.or.accessibility")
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
        let appName = running?.localizedName ?? L10n.tr("apps")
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
            menuNotice = L10n.tr("grant.accessibility.access.in.permissions")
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
            if menu?.isEmpty != false { self.menuNotice = L10n.tr("no.readable.menu.shortcuts") }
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
            errorMessage = L10n.tr("active.app.changed.reopen.flykey.in.the.target")
            return
        }
        hidePalette()
        if let element = entry.element {
            var owner: pid_t = 0
            guard AXUIElementGetPid(element, &owner) == .success, owner == pid else { return }
            AXUIElementSetMessagingTimeout(element, 0.2)
            if AXUIElementPerformAction(element, kAXPressAction as CFString) != .success {
                errorMessage = L10n.tr("action.unavailable.reload.menus")
            }
        } else if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  !KeyboardShortcutSimulator.send(entry.shortcut) {
            errorMessage = L10n.tr("cannot.send.check.shortcut.format.or.use.a", "\(entry.shortcut)")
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
        ShortcutEntry(id: "system:spotlight", group: L10n.tr("system"), title: L10n.tr("spotlight.search"), shortcut: "⌘ Space", element: nil),
        ShortcutEntry(id: "system:switcher", group: L10n.tr("system"), title: L10n.tr("switch.apps"), shortcut: "⌘ ⇥", element: nil),
        ShortcutEntry(id: "system:lock", group: L10n.tr("system"), title: L10n.tr("lock.screen"), shortcut: "⌃⌘Q", element: nil),
        ShortcutEntry(id: "system:screenshot", group: L10n.tr("system"), title: L10n.tr("screenshot.tools"), shortcut: "⇧⌘5", element: nil),
        ShortcutEntry(id: "system:fullscreen", group: L10n.tr("system"), title: L10n.tr("capture.area"), shortcut: "⇧⌘4", element: nil),
        ShortcutEntry(id: "system:emoji", group: L10n.tr("system"), title: L10n.tr("emoji.symbols"), shortcut: "⌃⌘Space", element: nil),
        ShortcutEntry(id: "system:forcequit", group: L10n.tr("system"), title: L10n.tr("force.quit"), shortcut: "⌥⌘Esc", element: nil),
        ShortcutEntry(id: "system:minimize", group: L10n.tr("system"), title: L10n.tr("minimize.window"), shortcut: "⌘M", element: nil),
        ShortcutEntry(id: "system:hide", group: L10n.tr("system"), title: L10n.tr("hide.active.app"), shortcut: "⌘H", element: nil),
        ShortcutEntry(id: "system:back", group: L10n.tr("switch"), title: L10n.tr("switch.apps.in.reverse"), shortcut: "⇧⌘⇥", element: nil),
        ShortcutEntry(id: "system:window", group: L10n.tr("switch"), title: L10n.tr("cycle.app.windows"), shortcut: "⌘`", element: nil),
        ShortcutEntry(id: "system:full", group: L10n.tr("windows"), title: L10n.tr("toggle.full.screen"), shortcut: "⌃⌘F", element: nil),
        ShortcutEntry(id: "system:other", group: L10n.tr("windows"), title: L10n.tr("hide.other.apps"), shortcut: "⌥⌘H", element: nil),
        ShortcutEntry(id: "system:screen", group: L10n.tr("screenshot"), title: L10n.tr("capture.full.screen"), shortcut: "⇧⌘3", element: nil),
        ShortcutEntry(id: "system:clip", group: L10n.tr("screenshot"), title: L10n.tr("copy.area.screenshot"), shortcut: "⌃⇧⌘4", element: nil),
        ShortcutEntry(id: "system:paste", group: L10n.tr("edit"), title: L10n.tr("paste.and.match.style"), shortcut: "⌥⇧⌘V", element: nil),
        ShortcutEntry(id: "system:spaceleft", group: L10n.tr("desktop"), title: L10n.tr("previous.desktop"), shortcut: "⌃←", element: nil),
        ShortcutEntry(id: "system:spaceright", group: L10n.tr("desktop"), title: L10n.tr("next.desktop"), shortcut: "⌃→", element: nil),
        ShortcutEntry(id: "system:mc", group: L10n.tr("desktop"), title: L10n.tr("mission.control"), shortcut: "⌃↑", element: nil),
        ShortcutEntry(id: "system:expose", group: L10n.tr("desktop"), title: L10n.tr("app.windows"), shortcut: "⌃↓", element: nil),
        ShortcutEntry(id: "system:quit", group: L10n.tr("system"), title: L10n.tr("quit.active.app"), shortcut: "⌘Q", element: nil)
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
            QuickSearchHeader(symbol: "keyboard", prompt: L10n.tr("search.shortcuts"), query: $search, close: controller.hidePalette) {
                if controller.readingMenu { ProgressView().controlSize(.small) }
                Text(L10n.tr("double.click.to.run.esc.to.close")).font(.callout).foregroundStyle(.secondary)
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
                Toggle(L10n.tr("double.tap.for.flykey"), isOn: $controller.isEnabled).toggleStyle(.switch)
                Spacer()
                if controller.isEnabled {
                    Text(controller.currentApplicationName).lineLimit(1).foregroundStyle(.secondary)
                }
                Button(L10n.tr("view.taio.shortcuts")) { controller.showPalette() }
            }.padding(.horizontal, ToolStyle.inset).padding(.vertical, 12)
            Divider()
            if !controller.isEnabled {
                ToolEmptyState(title: L10n.tr("flykey.is.off"), symbol: "keyboard",
                               message: L10n.tr("enable.flykey.switch.apps.and.tap.twice.for")) {
                    Button(L10n.tr("enable.flykey")) { controller.isEnabled = true }.buttonStyle(.borderedProminent)
                }
            } else {
                PermissionInlineBanner(permission: .accessibility, title: L10n.tr("reading.menus.requires.accessibility.access"),
                                       detail: L10n.tr("after.granting.access.double.tap.to.see.menus"))
                FlyKeyColumns(controller: controller, search: search, interactive: false, selected: $selection)
                    .searchable(text: $search, placement: .toolbar, prompt: L10n.tr("search.shortcuts"))
            }
        }
        .navigationTitle(AppSection.shortcuts.title)
        .toolbar {
            if controller.isEnabled {
                Button { showCustomEditor = true } label: { Label(L10n.tr("add.custom"), systemImage: "plus") }
            }
        }
        .sheet(isPresented: $showCustomEditor) {
            CustomShortcutEditorView()
                .environmentObject(controller)
                .frame(width: 480, height: 330)
        }
        .alert("FlyKey", isPresented: Binding(get: { controller.errorMessage != nil }, set: { if !$0 { controller.errorMessage = nil } })) {
            Button(L10n.tr("ok")) { controller.errorMessage = nil }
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
                TextField(L10n.tr("app.name"), text: $appName)
                TextField("Bundle ID", text: $appBundleIdentifier)
                    .font(.system(.body, design: .monospaced))
                TextField(L10n.tr("menu.group"), text: $group)
                TextField(L10n.tr("shortcut.name"), text: $title)
                TextField(L10n.tr("shortcut.e.g.k"), text: $shortcut)
                Text(L10n.tr("taio.sends.the.specified.combination.with.command.shift"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .toolForm()
            .navigationTitle(L10n.tr("add.custom.shortcut"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.tr("cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("save")) {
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
