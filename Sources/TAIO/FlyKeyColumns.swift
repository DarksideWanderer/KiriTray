import SwiftUI

struct FlyKeyColumns: View {
    @ObservedObject var controller: FlyKeyController
    let search: String
    let interactive: Bool
    @Binding var selected: String?

    static func matches(_ entry: ShortcutEntry, query: String) -> Bool {
        guard !query.isEmpty else { return true }
        let text = entry.group + " " + entry.title + " " + entry.shortcut
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            if text.localizedCaseInsensitiveContains(String(word)) { return true }
            guard word.utf8.allSatisfy({ $0 < 128 }) else { return false }
            let key = word.lowercased()
                .replacingOccurrences(of: "command", with: "⌘").replacingOccurrences(of: "cmd", with: "⌘")
                .replacingOccurrences(of: "option", with: "⌥").replacingOccurrences(of: "alt", with: "⌥")
                .replacingOccurrences(of: "control", with: "⌃").replacingOccurrences(of: "ctrl", with: "⌃")
                .replacingOccurrences(of: "shift", with: "⇧")
            let parts = key.split(separator: "+")
            return !parts.isEmpty && parts.allSatisfy { entry.shortcut.localizedCaseInsensitiveContains(String($0)) }
        }
    }

    private func matches(_ entry: ShortcutEntry) -> Bool { Self.matches(entry, query: search) }

    var body: some View {
        let system = FlyKeyController.systemShortcuts.filter(matches)
        let app = controller.entries.filter { !$0.id.hasPrefix("system:") && matches($0) }
        HStack(spacing: 0) {
            column(L10n.tr("system.default"), symbol: "macwindow", items: system, empty: L10n.tr("no.matching.shortcuts"))
                .frame(minWidth: 264, idealWidth: 288, maxWidth: 306)
            Divider()
            column(controller.currentApplicationName,
                   symbol: "app", items: app,
                   empty: controller.readingMenu ? L10n.tr("reading.app.menus") :
                    (search.isEmpty ? controller.menuNotice ?? L10n.tr("switch.to.an.app.and.double.tap") : L10n.tr("no.matching.shortcuts")))
        }
        .onChange(of: search) { selected = nil }
    }

    private func column(_ title: String, symbol: String, items: [ShortcutEntry], empty: String) -> some View {
        VStack(spacing: 0) {
            HStack {
                Label(title, systemImage: symbol).font(.headline).lineLimit(1)
                Spacer()
                Text("\(items.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }.padding(.horizontal, 16).frame(height: 38).background(.quaternary.opacity(0.3))
            Divider()
            if items.isEmpty {
                Text(empty).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(items, selection: Binding(get: { items.contains { $0.id == selected } ? selected : nil },
                                               set: { if let value = $0 { selected = value } })) { entry in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.title).lineLimit(1).truncationMode(.middle)
                            if !entry.id.hasPrefix("system:") {
                                Text(entry.group).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                        }
                        Spacer(minLength: 2)
                        Text(entry.shortcut).font(.system(size: 12, weight: .semibold)).fixedSize()
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 5))
                    }
                    .frame(minHeight: 28).contentShape(Rectangle()).tag(entry.id)
                    .help(entry.group + " · " + entry.title + (interactive ? L10n.tr("double.click.to.run") : ""))
                    .onTapGesture(count: 2) { if interactive { controller.execute(entry) } }
                }.listStyle(.inset).scrollContentBackground(.hidden)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
