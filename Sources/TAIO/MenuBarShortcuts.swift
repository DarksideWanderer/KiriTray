import AppKit
import Carbon
import SwiftUI

struct MenuBarShortcut: Codable {
    let key: UInt32
    let modifiers: UInt32
    let label: String
}

@MainActor
final class MenuBarShortcuts: ObservableObject {
    @Published private(set) var values: [String: MenuBarShortcut] = [:]
    @Published var error: String?
    private var references: [String: EventHotKeyRef] = [:]
    private var itemIDs: [UInt32: String] = [:]
    private var handler: EventHandlerRef?
    private var nextID: UInt32 = 1
    private let activate: (String) -> Void
    private let key = "TAIO.iBar.shortcuts"

    init(activate: @escaping (String) -> Void) {
        self.activate = activate
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == 0x49424152 else { return OSStatus(eventNotHandledErr) }
            let target = Unmanaged<MenuBarShortcuts>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in if let item = target.itemIDs[id.id] { target.activate(item) } }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([String: MenuBarShortcut].self, from: data) {
            for (id, shortcut) in saved { set(shortcut, for: id) }
        }
    }

    func set(_ shortcut: MenuBarShortcut?, for item: String) {
        if let old = references[item] { UnregisterEventHotKey(old) }
        references[item] = nil; values[item] = nil
        if let shortcut {
            var reference: EventHotKeyRef?
            let id = nextID; nextID += 1
            let status = RegisterEventHotKey(shortcut.key, shortcut.modifiers, EventHotKeyID(signature: 0x49424152, id: id), GetApplicationEventTarget(), 0, &reference)
            if status == noErr, let reference {
                references[item] = reference; itemIDs[id] = item; values[item] = shortcut
            } else { error = L10n.tr("shortcut.in.use.choose.another") }
        }
        if let data = try? JSONEncoder().encode(values) { UserDefaults.standard.set(data, forKey: key) }
    }

    deinit {
        references.values.forEach { UnregisterEventHotKey($0) }
        if let handler { RemoveEventHandler(handler) }
    }
}

struct MenuBarShortcutButton: View {
    @ObservedObject var shortcuts: MenuBarShortcuts
    let itemID: String
    @State private var monitor: Any?
    @State private var recording = false

    var body: some View {
        Button(recording ? L10n.tr("press.shortcut") : shortcuts.values[itemID]?.label ?? L10n.tr("record.shortcut")) {
            stop()
            recording = true
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                if event.keyCode == 53 { stop(); return nil }
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                guard !flags.intersection([.command, .control, .option]).isEmpty else { return nil }
                var mods: UInt32 = 0
                var label = ""
                if flags.contains(.control) { mods |= UInt32(controlKey); label += "⌃" }
                if flags.contains(.option) { mods |= UInt32(optionKey); label += "⌥" }
                if flags.contains(.shift) { mods |= UInt32(shiftKey); label += "⇧" }
                if flags.contains(.command) { mods |= UInt32(cmdKey); label += "⌘" }
                label += event.charactersIgnoringModifiers?.uppercased() ?? L10n.tr("key", "\(event.keyCode)")
                shortcuts.set(MenuBarShortcut(key: UInt32(event.keyCode), modifiers: mods, label: label), for: itemID)
                stop()
                return nil
            }
        }
        .contextMenu { Button(L10n.tr("clear.shortcut")) { shortcuts.set(nil, for: itemID) } }
        .onDisappear { stop() }
        .alert(L10n.tr("shortcuts"), isPresented: Binding(get: { shortcuts.error != nil }, set: { if !$0 { shortcuts.error = nil } })) {
            Button(L10n.tr("ok")) { shortcuts.error = nil }
        } message: { Text(shortcuts.error ?? "") }
    }
    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil; recording = false
    }
}
