import SwiftUI

@MainActor
final class JunkStore: ObservableObject {
    @Published private(set) var report: JunkReport?
    @Published private(set) var scanning = false
    @Published private(set) var moving = false
    @Published var selected = Set<String>()
    @Published var notice: String?
    @Published var folder: URL?
    @Published var days = 30
    @Published var minimumMiB = 0
    @Published var kinds = Set(JunkKind.allCases)
    @Published private(set) var progress: JunkScanner.Progress?
    private var generation = UUID()
    private var task: Task<Void, Never>?

    func clear() {
        report = nil
        selected.removeAll()
        notice = nil
    }

    func scan(limit: Int = 5_000) {
        guard !scanning, !moving else { return }
        clear()
        scanning = true
        progress = nil
        generation = UUID()
        let token = generation
        let minimum = Int64(minimumMiB) * 1_048_576
        let types = folder == nil ? kinds : Set(JunkKind.allCases)
        let update: @Sendable (JunkScanner.Progress) -> Void = { [weak self] value in
            Task { @MainActor in
                guard let self, self.generation == token, self.scanning else { return }
                self.progress = value
            }
        }
        let roots = folder.map { [JunkScanner.Root(url: $0, kind: nil)] } ?? JunkScanner.standardRoots
        let cutoff = Date().addingTimeInterval(-86400 * Double(days))
        task = Task {
            defer { scanning = false; task = nil; progress = nil }
            do {
                let result = try await BackgroundWork.run { try JunkScanner.scan(roots: roots, cutoff: cutoff, limit: limit, minimumBytes: minimum, kinds: types, progress: update) }
                try Task.checkCancellation()
                report = result
            } catch is CancellationError { }
            catch { notice = error.localizedDescription }
        }
    }

    func stop() { task?.cancel() }

    func trash(_ confirmed: [JunkCandidate]) {
        guard !moving, !scanning, !confirmed.isEmpty else { return }
        moving = true
        Task {
            defer { moving = false }
            do {
                let result = try await BackgroundWork.run { JunkScanner.moveToTrash(confirmed) }
                report?.removeMoved(result.moved)
                selected.removeAll()
                notice = L10n.tr("trashed.skipped", "\(result.moved.count)", "\(result.failed.count)") +
                    result.failed.prefix(3).joined(separator: "  ")
            } catch { notice = error.localizedDescription }
        }
    }
}

struct JunkView: View {
    @StateObject private var store = JunkStore()
    @State private var category: JunkKind?
    @State private var pending: [JunkCandidate] = []
    @State private var query = ""
    @State private var oldestFirst = false
    @State private var expanded = false

    private var visible: [JunkCandidate] {
        let filtered = (store.report?.items ?? []).filter {
            (category == nil || category == $0.kind) && (query.isEmpty || $0.url.path.localizedCaseInsensitiveContains(query))
        }
        return oldestFirst ? filtered.sorted { $0.snapshot.modified < $1.snapshot.modified } : filtered
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.scanning {
                VStack(spacing: 14) {
                    ProgressView()
                    if let progress = store.progress {
                        Text(L10n.tr("checking", "\(progress.folder)")).font(.headline)
                        Text(L10n.tr("checked.matched", "\(progress.scanned)", "\(progress.matches)", TAIOFormat.bytes(progress.bytes)))
                            .monospacedDigit().foregroundStyle(.secondary)
                    } else { Text(L10n.tr("checking.files")) }
                    Button(L10n.tr("stop")) { store.stop() }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let report = store.report {
                VStack(spacing: 0) {
                    ToolOptionRow(title: L10n.tr("scan.scope"), symbol: "folder") {
                        Text(store.folder?.path ?? L10n.tr("favorite.folders")).lineLimit(1).truncationMode(.middle)
                        Text(L10n.tr("d.ago", "\(store.days)")).foregroundStyle(.secondary)
                        Button(L10n.tr("adjust.filters")) { store.clear() }
                        Button(L10n.tr("change")) { selectFolder() }
                        if store.folder != nil { Button(L10n.tr("restore.defaults")) { store.folder = nil; store.clear() } }
                    }.disabled(store.moving)
                    Divider()
                    results(report).searchable(text: $query, prompt: L10n.tr("search.name.or.path"))
                }
            } else {
                ToolLauncher(heading: L10n.tr("choose.scan.scope"), hint: L10n.tr("scan.only.lists.candidates.select.and.confirm.to")) {
                    ToolActionTile(title: L10n.tr("scan.common.folders"), symbol: "doc.text.magnifyingglass", detail: L10n.tr("user.caches.logs.and.temp.files")) {
                        store.folder = nil
                        scan()
                    }.disabled(store.kinds.isEmpty)
                    ToolActionTile(title: store.folder == nil ? L10n.tr("choose.folder.diskspaceview") : L10n.tr("scan.selected.folder"),
                                   symbol: "folder", detail: L10n.tr("logs.rotated.logs.and.temp.files")) {
                        if store.folder == nil { selectFolder() }
                        if store.folder != nil { scan() }
                    }
                } options: {
                    ToolOptionRow(title: L10n.tr("last.modified"), symbol: "clock") {
                        Picker(L10n.tr("modified"), selection: $store.days) {
                            ForEach([7, 30, 90, 180], id: \.self) { Text(L10n.tr("d.ago", "\($0)")).tag($0) }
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
                    ToolOptionRow(title: L10n.tr("favorite.folders"), symbol: "line.3.horizontal.decrease") {
                        ForEach(JunkKind.allCases) { kind in
                            Toggle(kind.title, isOn: Binding(get: { store.kinds.contains(kind) }, set: {
                                if $0 { store.kinds.insert(kind) } else { store.kinds.remove(kind) }
                            })).toggleStyle(.checkbox).fixedSize()
                        }
                    }
                    if let folder = store.folder {
                        Divider().padding(.leading, 44)
                        ToolOptionRow(title: L10n.tr("selected.folder"), symbol: "folder") {
                            Text(folder.path).lineLimit(1).truncationMode(.middle)
                            Button(L10n.tr("change")) { selectFolder() }
                            Button(L10n.tr("clear.clipboardview")) { store.folder = nil; store.clear() }
                        }
                    }
                }
            }
            if let notice = store.notice {
                Text(notice).font(.callout).foregroundStyle(.secondary).padding(12).textSelection(.enabled)
            }
        }
        .toolbar {
            if store.report != nil {
                Button(L10n.tr("rescan"), systemImage: "arrow.clockwise") { scan() }.disabled(store.moving)
                Button(L10n.tr("clear.results.junkview"), systemImage: "xmark.circle") { store.clear() }.disabled(store.moving)
            }
        }
        .confirmationDialog(L10n.tr("move.selection.to.trash.junkview", "\(pending.count)"), isPresented: Binding(
            get: { !pending.isEmpty }, set: { if !$0 { pending = [] } }
        ), presenting: pending) { items in
            Button(L10n.tr("move.to.trash.diskspaceview"), role: .destructive) { store.trash(items) }
        } message: { items in
            Text(items.prefix(3).map(\.url.lastPathComponent).formatted(.list(type: .and).locale(L10n.current.locale)) + (items.count > 3 ? L10n.tr("and.more") : "") + L10n.tr("changed.files.are.skipped"))
        }
        .onDisappear { store.stop() }
    }

    private func selectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        if panel.runModal() == .OK { store.folder = panel.url; store.clear() }
    }

    private func scan(more: Bool = false) {
        query = ""
        category = nil
        expanded = more
        store.scan(limit: more ? 20_000 : 5_000)
    }

    private func results(_ report: JunkReport) -> some View {
        let rows = visible
        let selected = rows.filter { store.selected.contains($0.id) }
        let bulk = JunkReport.bulkIDs(rows)
        let size = report.bytesByKind
        let total = TAIOFormat.bytes(report.totalBytes)
        return VStack(alignment: .leading, spacing: 0) {
            Picker(L10n.tr("type"), selection: $category) {
                Text(L10n.tr("all.junkview", "\(total)")).tag(nil as JunkKind?)
                ForEach(JunkKind.allCases) { kind in
                    Text(kind.title + " · " + TAIOFormat.bytes(size[kind] ?? 0)).tag(Optional(kind))
                }
            }.pickerStyle(.segmented).labelsHidden().padding(.horizontal, ToolStyle.inset).padding(.vertical, 12)
            HStack {
                Text(L10n.tr("checked.matched.inaccessible", "\(report.scanned)", "\(report.matches)", "\(report.unreadable)"))
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                if report.truncated && !expanded { Button(L10n.tr("show.more.results")) { scan(more: true) } }
                Picker(L10n.tr("sort"), selection: $oldestFirst) {
                    Text(L10n.tr("largest")).tag(false)
                    Text(L10n.tr("oldest")).tag(true)
                }.labelsHidden().fixedSize()
            }.padding(.horizontal, ToolStyle.inset).padding(.bottom, 8)
            if report.truncated {
                Text(L10n.tr("showing.the.largest.totals.include.all.matches", "\(report.items.count)"))
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, ToolStyle.inset)
            }
            if category == .residual || (category == nil && report.counts[.residual, default: 0] > 0) {
                Text(L10n.tr("possible.leftovers.mean.no.related.app.was.found"))
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, ToolStyle.inset)
            }
            List(rows) { item in
                HStack {
                    Toggle("", isOn: Binding(get: { store.selected.contains(item.id) }, set: {
                        if $0 { store.selected.insert(item.id) } else { store.selected.remove(item.id) }
                    })).labelsHidden().toggleStyle(.checkbox).accessibilityLabel(item.url.lastPathComponent)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Text(item.url.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Text(item.kind.title).foregroundStyle(.secondary)
                    Text(Date(timeIntervalSince1970: Double(item.snapshot.modified)), format: .dateTime.year().month(.twoDigits).day(.twoDigits)).foregroundStyle(.secondary)
                    Text(TAIOFormat.bytes(item.snapshot.allocated)).monospacedDigit().frame(width: 85, alignment: .trailing)
                    Button(L10n.tr("show.in.finder.junkview"), systemImage: "magnifyingglass") {
                        NSWorkspace.shared.activateFileViewerSelecting([item.url])
                    }.labelStyle(.iconOnly).buttonStyle(.borderless)
                }.help(item.url.path)
            }.overlay {
                if rows.isEmpty {
                    ToolEmptyState(title: L10n.tr("no.matching.files"), symbol: "checkmark.circle",
                                   message: L10n.tr("change.filters.or.choose.another.folder"))
                }
            }
            Divider()
            HStack {
                Text(L10n.tr("shown.selected", "\(rows.count)", "\(selected.count)", TAIOFormat.bytes(selected.reduce(0) { $0 + $1.snapshot.allocated })))
                Spacer()
                Button(L10n.tr("select.listed")) { store.selected.formUnion(bulk) }.disabled(bulk.isEmpty || bulk.isSubset(of: store.selected))
                    .help(L10n.tr("select.filtered.items.except.possible.leftovers"))
                Button(L10n.tr("deselect")) { store.selected.removeAll() }.disabled(store.selected.isEmpty)
                Button(L10n.tr("move.to.trash"), role: .destructive) { pending = selected }.disabled(selected.isEmpty)
            }.padding(12)
        }.disabled(store.moving)
        .onChange(of: category) { store.selected.removeAll() }
        .onChange(of: query) { store.selected.removeAll() }
    }
}
