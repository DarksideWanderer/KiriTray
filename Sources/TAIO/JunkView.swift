import SwiftUI

struct JunkView: View {
    @StateObject private var store = JunkStore()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.scanning || store.moving {
                progress
            } else if let index = store.index {
                JunkResults(store: store, index: index)
            } else {
                launcher
            }
            if let notice = store.notice {
                Divider()
                Label(notice, systemImage: "info.circle").font(.callout).padding(12)
            }
        }
        .toolbar {
            if store.index != nil && !store.moving {
                Button(L10n.tr("rescan"), systemImage: "arrow.clockwise") { store.scan() }
                Button(L10n.tr("junk.clear"), systemImage: "xmark.circle") { store.clear() }
            }
        }
        .onDisappear { store.stop() }
    }

    private var progress: some View {
        VStack(spacing: 14) {
            if store.moving {
                ProgressView(value: Double(store.processed), total: Double(store.planned)).frame(width: 240)
                Text(L10n.tr("junk.moving", String(store.processed), String(store.planned)))
            } else {
                ProgressView()
                if let progress = store.progress {
                    Text(L10n.tr("checking", progress.folder)).font(.headline)
                    Text(L10n.tr("checked.matched", String(progress.scanned), String(progress.matches),
                                 TAIOFormat.bytes(progress.bytes))).monospacedDigit().foregroundStyle(.secondary)
                } else { Text(L10n.tr("checking.files")) }
            }
            Button(L10n.tr("stop")) { store.stop() }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func include(_ kind: JunkKind) -> Binding<Bool> {
        Binding(get: { store.kinds.contains(kind) }, set: {
            if $0 { store.kinds.insert(kind) } else { store.kinds.remove(kind) }
        })
    }

    private var launcher: some View {
        ToolLauncher(heading: L10n.tr("choose.scan.scope"),
                     hint: L10n.tr("junk.scan.hint")) {
            ToolActionTile(title: L10n.tr("scan.common.folders"), symbol: "doc.text.magnifyingglass",
                           detail: L10n.tr("junk.default.detail")) {
                store.folder = nil
                store.scan()
            }.disabled(store.kinds.isEmpty)
            ToolActionTile(title: store.folder == nil ? L10n.tr("choose.folder.diskspaceview") : L10n.tr("scan.selected.folder"),
                           symbol: "folder", detail: L10n.tr("logs.rotated.logs.and.temp.files")) {
                if store.folder == nil { selectFolder() }
                if store.folder != nil { store.scan() }
            }
        } options: {
            ToolOptionRow(title: L10n.tr("last.modified"), symbol: "clock") {
                Picker(L10n.tr("modified"), selection: $store.days) {
                    Text(L10n.tr("junk.all.time")).tag(0)
                    ForEach([7, 30, 90, 180], id: \.self) { Text(L10n.tr("junk.older", String($0))).tag($0) }
                }.labelsHidden().fixedSize()
            }
            Divider().padding(.leading, 44)
            ToolOptionRow(title: L10n.tr("min.usage"), symbol: "internaldrive") {
                Picker(L10n.tr("min.usage"), selection: $store.minimumMiB) {
                    Text(L10n.tr("any")).tag(0)
                    ForEach([1, 10, 50, 100, 500], id: \.self) { Text("\($0) MiB").tag($0) }
                }.labelsHidden().fixedSize()
            }
            Divider().padding(.leading, 44)
            ToolOptionRow(title: L10n.tr("junk.standard.categories"), symbol: "square.grid.2x2") {
                Menu {
                    ForEach(JunkKind.allCases.filter { $0 != .installer && $0 != .trash }) { kind in
                        Toggle(kind.title, isOn: include(kind))
                    }
                } label: {
                    Text(L10n.tr("junk.types", String(store.kinds.subtracting([.installer, .trash]).count)))
                }.fixedSize()
            }
            Divider().padding(.leading, 44)
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.tr("junk.optional")).font(.headline)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 195), alignment: .leading)], alignment: .leading, spacing: 10) {
                    Toggle(L10n.tr("junk.containers"), isOn: $store.containers)
                    Toggle(L10n.tr("junk.downloads"), isOn: include(.installer))
                    Toggle(L10n.tr("junk.bin.usage"), isOn: include(.trash))
                }.toggleStyle(.checkbox)
                Text(L10n.tr("junk.optional.note")).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }.padding(15)
            if let folder = store.folder {
                Divider()
                ToolOptionRow(title: L10n.tr("selected.folder"), symbol: "folder") {
                    Text(folder.path).lineLimit(1).truncationMode(.middle)
                    Button(L10n.tr("change")) { selectFolder() }
                    Button(L10n.tr("clear.clipboardview")) { store.folder = nil }
                }
            }
        }
    }

    private func selectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        if panel.runModal() == .OK { store.folder = panel.url }
    }
}

extension JunkRisk {
    var color: Color {
        switch self {
        case .recommended: .green
        case .review: .orange
        case .protected: .secondary
        }
    }
    var icon: String {
        switch self {
        case .recommended: "checkmark.circle"
        case .review: "eye"
        case .protected: "lock"
        }
    }
}
