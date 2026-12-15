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
                notice = "已移到废纸篓 \(result.moved.count) 项，跳过 \(result.failed.count) 项。" +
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
                        Text("正在检查 \(progress.folder)").font(.headline)
                        Text("已检查 \(progress.scanned) 项 · 匹配 \(progress.matches) 项 · \(TAIOFormat.bytes.string(fromByteCount: progress.bytes))")
                            .monospacedDigit().foregroundStyle(.secondary)
                    } else { Text("正在检查文件…") }
                    Button("停止") { store.stop() }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let report = store.report {
                VStack(spacing: 0) {
                    ToolOptionRow(title: "扫描范围", symbol: "folder") {
                        Text(store.folder?.path ?? "常用目录").lineLimit(1).truncationMode(.middle)
                        Text("\(store.days) 天前").foregroundStyle(.secondary)
                        Button("调整条件") { store.clear() }
                        Button("更改…") { selectFolder() }
                        if store.folder != nil { Button("恢复默认") { store.folder = nil; store.clear() } }
                    }.disabled(store.moving)
                    Divider()
                    results(report).searchable(text: $query, prompt: "搜索文件名或路径")
                }
            } else {
                ToolLauncher(heading: "选择扫描范围", hint: "扫描只列出候选文件。勾选并确认后，才会移到废纸篓。") {
                    ToolActionTile(title: "扫描常用目录", symbol: "doc.text.magnifyingglass", detail: "用户缓存、日志和临时文件") {
                        store.folder = nil
                        scan()
                    }.disabled(store.kinds.isEmpty)
                    ToolActionTile(title: store.folder == nil ? "选择文件夹" : "扫描所选目录",
                                   symbol: "folder", detail: "日志、轮转日志和临时文件") {
                        if store.folder == nil { selectFolder() }
                        if store.folder != nil { scan() }
                    }
                } options: {
                    ToolOptionRow(title: "最后修改时间", symbol: "clock") {
                        Picker("修改时间", selection: $store.days) {
                            ForEach([7, 30, 90, 180], id: \.self) { Text("\($0) 天前").tag($0) }
                        }.labelsHidden().fixedSize()
                    }
                    Divider().padding(.leading, 44)
                    ToolOptionRow(title: "最小占用", symbol: "internaldrive") {
                        Picker("最小占用", selection: $store.minimumMiB) {
                            Text("不限").tag(0)
                            ForEach([1, 10, 50, 100, 500], id: \.self) { Text("\($0) MiB").tag($0) }
                        }.labelsHidden().fixedSize()
                    }
                    Divider().padding(.leading, 44)
                    ToolOptionRow(title: "常用目录", symbol: "line.3.horizontal.decrease") {
                        ForEach(JunkKind.allCases) { kind in
                            Toggle(kind.rawValue, isOn: Binding(get: { store.kinds.contains(kind) }, set: {
                                if $0 { store.kinds.insert(kind) } else { store.kinds.remove(kind) }
                            })).toggleStyle(.checkbox).fixedSize()
                        }
                    }
                    if let folder = store.folder {
                        Divider().padding(.leading, 44)
                        ToolOptionRow(title: "所选目录", symbol: "folder") {
                            Text(folder.path).lineLimit(1).truncationMode(.middle)
                            Button("更改…") { selectFolder() }
                            Button("清除") { store.folder = nil; store.clear() }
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
                Button("重新扫描", systemImage: "arrow.clockwise") { scan() }.disabled(store.moving)
                Button("清除结果", systemImage: "xmark.circle") { store.clear() }.disabled(store.moving)
            }
        }
        .confirmationDialog("将这 \(pending.count) 个文件移到废纸篓？", isPresented: Binding(
            get: { !pending.isEmpty }, set: { if !$0 { pending = [] } }
        ), presenting: pending) { items in
            Button("移到废纸篓", role: .destructive) { store.trash(items) }
        } message: { items in
            Text(items.prefix(3).map(\.url.lastPathComponent).joined(separator: "、") + (items.count > 3 ? " 等" : "") + "。文件发生变化时会跳过。")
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
        let total = TAIOFormat.bytes.string(fromByteCount: report.totalBytes)
        return VStack(alignment: .leading, spacing: 0) {
            Picker("类型", selection: $category) {
                Text("全部 · \(total)").tag(nil as JunkKind?)
                ForEach(JunkKind.allCases) { kind in
                    Text(kind.rawValue + " · " + TAIOFormat.bytes.string(fromByteCount: size[kind] ?? 0)).tag(Optional(kind))
                }
            }.pickerStyle(.segmented).labelsHidden().padding(.horizontal, ToolStyle.inset).padding(.vertical, 12)
            HStack {
                Text("已检查 \(report.scanned) 项 · 匹配 \(report.matches) 项 · 无法访问 \(report.unreadable) 项")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                if report.truncated && !expanded { Button("扩大结果范围") { scan(more: true) } }
                Picker("排序", selection: $oldestFirst) {
                    Text("占用最大").tag(false)
                    Text("修改最早").tag(true)
                }.labelsHidden().fixedSize()
            }.padding(.horizontal, ToolStyle.inset).padding(.bottom, 8)
            if report.truncated {
                Text("仅展示占用最大的 \(report.items.count) 项。分类容量包含全部匹配项。")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, ToolStyle.inset)
            }
            if category == .residual || (category == nil && report.counts[.residual, default: 0] > 0) {
                Text("疑似残留仅表示未找到对应应用。请逐项核对，批量勾选会跳过这些文件。")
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
                    Text(item.kind.rawValue).foregroundStyle(.secondary)
                    Text(Date(timeIntervalSince1970: Double(item.snapshot.modified)), format: .dateTime.year().month(.twoDigits).day(.twoDigits)).foregroundStyle(.secondary)
                    Text(TAIOFormat.bytes.string(fromByteCount: item.snapshot.allocated)).monospacedDigit().frame(width: 85, alignment: .trailing)
                    Button("在 Finder 显示", systemImage: "magnifyingglass") {
                        NSWorkspace.shared.activateFileViewerSelecting([item.url])
                    }.labelStyle(.iconOnly).buttonStyle(.borderless)
                }.help(item.url.path)
            }.overlay {
                if rows.isEmpty {
                    ToolEmptyState(title: "没有符合条件的文件", symbol: "checkmark.circle",
                                   message: "可以更改筛选条件或选择其他目录。")
                }
            }
            Divider()
            HStack {
                Text("当前 \(rows.count) 项 · 选中 \(selected.count) 项 · \(TAIOFormat.bytes.string(fromByteCount: selected.reduce(0) { $0 + $1.snapshot.allocated }))")
                Spacer()
                Button("勾选当前列表") { store.selected.formUnion(bulk) }.disabled(bulk.isEmpty || bulk.isSubset(of: store.selected))
                    .help("仅勾选当前筛选范围，跳过疑似残留")
                Button("取消选择") { store.selected.removeAll() }.disabled(store.selected.isEmpty)
                Button("移到废纸篓…", role: .destructive) { pending = selected }.disabled(selected.isEmpty)
            }.padding(12)
        }.disabled(store.moving)
        .onChange(of: category) { store.selected.removeAll() }
        .onChange(of: query) { store.selected.removeAll() }
    }
}
