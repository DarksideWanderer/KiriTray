import AppKit
import ApplicationServices

/// Detect two completed, unmodified taps. Key counts disqualify normal
/// shortcuts without installing a monitor for the characters being typed.
struct CommandTapGesture {
    private var down: (time: TimeInterval, count: UInt32)?
    private var last: (time: TimeInterval, count: UInt32)?

    mutating func receive(_ flags: NSEvent.ModifierFlags, at time: TimeInterval, keyCount: UInt32) -> Bool {
        if flags == .command {
            if down == nil { down = (time, keyCount) }
            return false
        }
        defer { down = nil }
        guard flags.isEmpty, let down, down.count == keyCount, time - down.time < 0.35 else {
            last = nil
            return false
        }
        if let last, last.count == keyCount, time - last.time <= 0.42 {
            self.last = nil
            return true
        }
        last = (time, keyCount)
        return false
    }
}

final class FlyKeyMenuReader {
    private var remaining = 1800
    private let deadline = ProcessInfo.processInfo.systemUptime + 1.4
    private var expired: Bool { Task.isCancelled || ProcessInfo.processInfo.systemUptime >= deadline }

    func readMenuShortcuts(pid: pid_t, appName: String) -> [ShortcutEntry] {
        let application = AXUIElementCreateApplication(pid)
        guard let ref = attribute(application, kAXMenuBarAttribute), CFGetTypeID(ref) == AXUIElementGetTypeID() else { return [] }
        let menuBar = unsafeBitCast(ref, to: AXUIElement.self)
        var seen = Set<String>()
        return collect(menu: menuBar, appName: appName, path: [], depth: 0).filter {
            seen.insert("\($0.group)\u{0}\($0.title)\u{0}\($0.shortcut)").inserted
        }
    }

    private static let fields = [kAXRoleAttribute, kAXTitleAttribute, kAXMenuItemCmdCharAttribute,
                                 kAXMenuItemCmdVirtualKeyAttribute, kAXMenuItemCmdGlyphAttribute,
                                 kAXMenuItemCmdModifiersAttribute, kAXChildrenAttribute] as [String]

    private func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        guard !expired else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.08)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    // One IPC per menu node. An AX error for an unsupported field is local to
    // that field. Fall back for apps that reject multi-attribute queries.
    private func attributes(_ element: AXUIElement) -> [Any] {
        var values: CFArray?
        AXUIElementSetMessagingTimeout(element, 0.08)
        if AXUIElementCopyMultipleAttributeValues(element, Self.fields as CFArray, [], &values) == .success,
           let values = values as? [Any], values.count == Self.fields.count { return values }
        return Self.fields.map { attribute(element, $0) ?? NSNull() }
    }

    private func collect(menu element: AXUIElement, appName: String, path: [String], depth: Int) -> [ShortcutEntry] {
        guard !expired, remaining > 0, depth < 18 else { return [] }
        remaining -= 1
        let values = attributes(element)
        let role = values[0] as? String
        let title = values[1] as? String ?? ""
        if depth == 1, role == kAXMenuBarItemRole as String,
           title == "Apple" || title == "苹果" || title == "蘋果" || title == "" { return [] }
        var result: [ShortcutEntry] = []
        if role == kAXMenuItemRole as String, !title.isEmpty,
           let shortcut = FlyKeyName.shortcut(character: values[2] as? String, virtual: values[3] as? Int,
                                              glyph: values[4] as? Int, modifiers: values[5] as? Int ?? 0) {
            let group = path.isEmpty ? appName : path.joined(separator: " › ")
            result.append(ShortcutEntry(id: "\(remaining):\(group):\(title):\(shortcut)", group: group,
                                        title: title, shortcut: shortcut, element: element))
        }
        if let children = values[6] as? [AXUIElement] {
            let next = title.isEmpty || path.last == title || depth == 0 ? path : path + [title]
            for child in children {
                guard !expired, remaining > 0 else { break }
                result += collect(menu: child, appName: appName, path: next, depth: depth + 1)
            }
        }
        return result
    }
}

enum FlyKeyName {
    static let virtual: [Int: String] = [
        36:"↩", 48:"⇥", 49:"Space", 51:"⌫", 53:"Esc", 71:"Clear", 76:"⌤",
        114:"Help", 115:"Home", 116:"PgUp", 117:"⌦", 119:"End", 121:"PgDn",
        123:"←", 124:"→", 125:"↓", 126:"↑"
    ]
    static let functions = [122,120,99,118,96,97,98,100,101,109,103,111,105,107,113,106,64,79,80,90]
    private static let glyphs = [2:"⇥",3:"⇤",4:"⌤",9:"Space",10:"⌦",11:"↩",12:"↩",23:"⌫",27:"Esc",28:"Clear",
                                 98:"PgUp",100:"←",101:"→",102:"Home",103:"Help",104:"↑",105:"End",106:"↓",107:"PgDn"]
    private static let special: [UInt32: String] = [
        3:"⌤",8:"⌫",9:"⇥",10:"↩",13:"↩",25:"⇤",27:"Esc",28:"←",29:"→",30:"↑",31:"↓",32:"Space",127:"⌫",
        0xf700:"↑",0xf701:"↓",0xf702:"←",0xf703:"→",0xf727:"Insert",0xf728:"⌦",0xf729:"Home",
        0xf72b:"End",0xf72c:"PgUp",0xf72d:"PgDn",0xf746:"Help"
    ]
    static func shortcut(character: String?, virtual: Int?, glyph: Int?, modifiers: Int) -> String? {
        guard let key = name(character, virtual, glyph) else { return nil }
        return (modifiers & 4 != 0 ? "⌃" : "") + (modifiers & 2 != 0 ? "⌥" : "")
            + (modifiers & 1 != 0 ? "⇧" : "") + (modifiers & 8 == 0 ? "⌘" : "") + key
    }

    private static func name(_ character: String?, _ code: Int?, _ glyph: Int?) -> String? {
        if let character, !character.isEmpty {
            if let value = character.unicodeScalars.first?.value, character.unicodeScalars.count == 1 {
                if let mapped = special[value] { return mapped }
                if (0xf704...0xf726).contains(value) { return "F\(value - 0xf703)" }
            }
            if character.unicodeScalars.allSatisfy({
                !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .privateUse && $0.value != 0xfffd
            }) { return character.uppercased() }
        }
        if let glyph {
            if let name = glyphs[glyph] { return name }
            if (111...122).contains(glyph) { return "F\(glyph-110)" }
            if (135...137).contains(glyph) { return "F\(glyph-122)" }
            if (143...146).contains(glyph) { return "F\(glyph-127)" }
        }
        guard let code else { return nil }
        if let index = functions.firstIndex(of: code) { return "F\(index + 1)" }
        if let name = virtual[code] { return name }
        return KeyboardShortcutSimulator.printable[code]
    }
}
