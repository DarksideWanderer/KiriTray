import SwiftUI

struct ClipboardView: View {
    private enum Pane: String, CaseIterable, Identifiable {
        case history, phrases, stack, settings
        var id: String { rawValue }
        var title: String { switch self { case .history: "历史"; case .phrases: "快捷短语"; case .stack: "堆栈"; case .settings: "设置" } }
        var symbol: String { switch self { case .history: "clock"; case .phrases: "text.quote"; case .stack: "square.stack.3d.up"; case .settings: "gearshape" } }
    }

    @EnvironmentObject private var store: ClipboardStore
    @EnvironmentObject private var permissions: PermissionCenter
    @State private var pane: Pane = .history
    @State private var search = ""
    @State private var kind: ClipboardKind?
    @State private var selection: ClipboardItem.ID?
    @State private var confirmClear = false

    private var filtered: [ClipboardItem] {
        store.items.filter { item in
            (kind == nil || item.kind == kind) &&
            (search.isEmpty || item.summary.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("页面", selection: $pane) {
                ForEach(Pane.allCases) { Text($0.title).tag($0) }
            }.toolPagePicker()
            Divider()
            switch pane {
            case .history: historyContent.searchable(text: $search, prompt: "搜索剪贴板")
            case .phrases: PhraseLibraryView()
            case .stack: ClipboardStackView()
            case .settings: ClipboardSettingsView()
            }
        }
        .scrollContentBackground(.hidden)
        .navigationTitle(AppSection.clipboard.title)
        .toolbar {
            ToolbarItemGroup {
                Button { store.showQuickPanel() } label: { Label("打开快捷面板", systemImage: "rectangle.on.rectangle") }
                if pane == .history {
                    Picker("类型", selection: $kind) {
                        Text("全部").tag(nil as ClipboardKind?)
                        ForEach(ClipboardKind.allCases, id: \.self) { Text($0.title).tag($0 as ClipboardKind?) }
                    }
                    .frame(width: 100)
                    Button { store.isMonitoring.toggle() } label: {
                        Label(store.isMonitoring ? "暂停" : "继续", systemImage: store.isMonitoring ? "pause" : "play")
                    }.help(store.isMonitoring ? "暂停记录" : "继续记录")
                    Menu {
                        Toggle("记录到堆栈", isOn: $store.stackMode)
                        Divider()
                        Button("清除未收藏的记录…", role: .destructive) { confirmClear = true }
                    } label: { Label("更多", systemImage: "ellipsis.circle") }
                }
            }
        }
        .alert("剪贴板", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("好") { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
        .confirmationDialog("清除所有未收藏的剪贴板历史？", isPresented: $confirmClear) {
            Button("清除", role: .destructive) { store.clearNonFavorites() }
        }
    }

    @ViewBuilder private var historyContent: some View {
        let rows = filtered
        if !rows.isEmpty {
            historyView(rows)
        } else if !search.isEmpty || kind != nil {
            ToolEmptyState(title: "没有匹配的记录", symbol: "magnifyingglass",
                           message: "试试其他关键词，或清除类型和搜索条件。") {
                Button("清除筛选") { search = ""; kind = nil }
            }
        } else if !store.isMonitoring {
            ToolEmptyState(title: "历史记录已暂停", symbol: "pause",
                           message: "恢复后只记录新复制的内容。") {
                Button("恢复记录") { store.isMonitoring = true }.buttonStyle(.borderedProminent)
            }
        } else if store.stackMode {
            ToolEmptyState(title: "正在记录到堆栈", symbol: "square.stack.3d.up",
                           message: "新复制的内容会进入堆栈。关闭堆栈模式后继续记录到历史。") {
                Button("查看堆栈") { pane = .stack }
                Button("关闭堆栈模式") { store.stackMode = false }
            }
        } else {
            ToolEmptyState(title: "还没有剪贴板历史", symbol: "clipboard",
                           message: "复制文字、链接、图片或文件后，按 ⌥⌘V 可以快速查找。排除列表中的应用不会被记录。") {
                Button("查看记录设置") { pane = .settings }
            }
        }
    }

    private func historyView(_ rows: [ClipboardItem]) -> some View {
        HSplitView {
            List(rows, selection: $selection) { item in
                ClipboardRow(item: item)
                    .tag(item.id)
                    .contextMenu {
                        Button("复制") { store.restore(item) }
                        if item.kind == .text { Button("复制为纯文本") { store.restore(item, plainText: true) } }
                        Button(item.isFavorite ? "取消收藏" : "收藏") { store.toggleFavorite(item) }
                        Divider()
                        Button("删除", role: .destructive) { store.delete(item) }
                    }
            }
            .frame(minWidth: 280, idealWidth: 360, maxHeight: .infinity)

            Group {
                if let item = rows.first(where: { $0.id == selection }) {
                    ClipboardDetail(item: item)
                } else {
                    ToolEmptyState(title: "选择剪贴板条目", symbol: "clipboard")
                }
            }
            .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct PhraseLibraryView: View {
    @EnvironmentObject private var store: ClipboardStore
    @State private var selection: ClipboardPhrase.ID?
    @State private var title = ""
    @State private var content = ""
    @State private var showEditor = false
    @State private var editingID: UUID?

    private var selectedPhrase: ClipboardPhrase? {
        store.phrases.first { $0.id == selection }
    }

    var body: some View {
        Group {
            if store.phrases.isEmpty {
                ToolEmptyState(title: "还没有快捷短语", symbol: "text.quote", message: "保存常用文字，之后可以直接复制。") {
                    Button("新建短语…") { newPhrase() }.buttonStyle(.borderedProminent)
                }
            } else {
                library
            }
        }
        .toolbar {
            Button { newPhrase() } label: { Label("新建短语", systemImage: "plus") }
        }
        .sheet(isPresented: $showEditor) {
            VStack(alignment: .leading, spacing: 14) {
                Text(editingID == nil ? "新建短语" : "编辑短语").font(.headline)
                TextField("标题", text: $title)
                TextEditor(text: $content)
                    .font(.body)
                    .frame(minHeight: 180)
                    .overlay { RoundedRectangle(cornerRadius: 8).stroke(.separator.opacity(0.4)) }
                HStack {
                    Spacer()
                    Button("取消") { showEditor = false }.keyboardShortcut(.cancelAction)
                    Button("保存") {
                        selection = store.addPhrase(title: title, content: content, replacing: editingID)
                        showEditor = false
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(20)
            .frame(width: 500, height: 360)
        }
    }

    private var library: some View {
        HSplitView {
            List(store.phrases, selection: $selection) { phrase in
                VStack(alignment: .leading, spacing: 3) {
                    Text(phrase.title).font(.headline)
                    Text(phrase.content).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                .padding(.vertical, 3)
                .tag(phrase.id)
                .contextMenu {
                    Button("复制") { store.copyPhrase(phrase) }
                    Button("编辑") { edit(phrase) }
                    Divider()
                    Button("删除", role: .destructive) { store.deletePhrase(phrase) }
                }
            }
            .frame(minWidth: 280, idealWidth: 330)

            Group {
                if let phrase = selectedPhrase {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            Text(phrase.title).font(.title2.bold())
                            Spacer()
                            Button("复制并粘贴") { store.copyPhrase(phrase) }
                                .buttonStyle(.borderedProminent)
                        }
                        ScrollView {
                            Text(phrase.content)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(20)
                } else {
                    ToolEmptyState(title: "选择或新建快捷短语", symbol: "text.quote")
                }
            }
            .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func newPhrase() {
        editingID = nil
        title = ""
        content = ""
        showEditor = true
    }

    private func edit(_ phrase: ClipboardPhrase) {
        title = phrase.title
        content = phrase.content
        selection = phrase.id
        editingID = phrase.id
        showEditor = true
    }
}

private struct ClipboardStackView: View {
    @EnvironmentObject private var store: ClipboardStore

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Toggle("记录到堆栈", isOn: $store.stackMode).toggleStyle(.switch)
                Spacer()
                Button("粘贴下一条") { store.pasteNextStackItem() }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.stackItems.isEmpty)
                Button("清空") { store.clearStack() }
                    .disabled(store.stackItems.isEmpty)
            }
            .padding(12)
            Divider()
            List(store.stackItems) { item in
                HStack {
                    Image(systemName: item.kind.symbol)
                    Text(item.summary).lineLimit(2)
                    Spacer()
                    Button("粘贴") {
                        if store.restore(item) { store.removeFromStack(item) }
                    }
                    Button { store.removeFromStack(item) } label: { Image(systemName: "trash") }
                }
            }
            .overlay {
                if store.stackItems.isEmpty {
                    ToolEmptyState(title: "复制堆栈为空", symbol: "square.stack.3d.up",
                                   message: store.stackMode ? "连续复制多个项目后，可以按顺序逐条粘贴。" : "打开「记录到堆栈」后，连续复制的内容会显示在这里。")
                }
            }
        }
    }
}

private struct ClipboardSettingsView: View {
    @EnvironmentObject private var store: ClipboardStore
    @EnvironmentObject private var permissions: PermissionCenter
    @State private var excludedApp = ""

    var body: some View {
        Form {
            PermissionInlineBanner(
                permission: .accessibility,
                title: "自动粘贴需要辅助功能权限",
                detail: "TAIO 只会在你选择“复制并粘贴”时发送一次 Command-V。", inset: false
            )

            Section("行为") {
                Text(store.quickPanelShortcutStatus)
                    .font(.callout)
                Toggle("恢复条目后自动粘贴", isOn: $store.autoPaste)
                Picker("快捷面板布局", selection: $store.panelLayout) {
                    ForEach(ClipboardPanelLayout.allCases) { Text($0.title).tag($0) }
                }
                Stepper("历史保留：\(store.retentionDays == 0 ? "永久" : "\(store.retentionDays) 天")", value: $store.retentionDays, in: 0...365, step: 1)
                Stepper("未收藏历史最多 \(store.historyLimit) 条", value: $store.historyLimit, in: 50...2_000, step: 50)
                Toggle("忽略连续重复内容", isOn: $store.ignoresDuplicates)
            }

            Section("隐私排除") {
                Text("以下 Bundle ID 的前台复制内容不会被记录。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(Array(store.excludedBundleIdentifiers).sorted(), id: \.self) { identifier in
                    HStack {
                        Text(identifier).font(.system(.caption, design: .monospaced))
                        Spacer()
                        Button("移除", role: .destructive) { store.excludedBundleIdentifiers.remove(identifier) }
                    }
                }
                HStack {
                    TextField("输入 Bundle ID", text: $excludedApp)
                        .textFieldStyle(.roundedBorder)
                    Button("添加") {
                        let value = excludedApp.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !value.isEmpty else { return }
                        store.excludedBundleIdentifiers.insert(value)
                        excludedApp = ""
                    }
                }
            }
        }.toolForm()
    }
}

private struct ClipboardRow: View {
    @EnvironmentObject private var store: ClipboardStore
    let item: ClipboardItem

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if item.kind == .image, let url = store.previewURL(for: item) {
                    FilePreview(url: url, maxPixels: 96, mode: .fill)
                } else {
                    Image(systemName: item.kind.symbol).font(.title3).foregroundStyle(.secondary)
                }
            }
            .frame(width: 42, height: 42)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.summary).lineLimit(2)
                Text(item.createdAt, style: .relative).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if item.isFavorite { Image(systemName: "pin.fill").foregroundStyle(.orange) }
        }
        .padding(.vertical, 3)
    }
}

private struct ClipboardDetail: View {
    @EnvironmentObject private var store: ClipboardStore
    let item: ClipboardItem

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label(item.kind.title, systemImage: item.kind.symbol).font(.headline)
                Spacer()
                Button(item.isFavorite ? "取消收藏" : "收藏") { store.toggleFavorite(item) }
                Button("复制") { store.restore(item) }.buttonStyle(.borderedProminent)
            }
            Divider()
            Group {
                switch item.kind {
                case .text:
                    ScrollView { Text(item.text ?? "").textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                case .image:
                    if let url = store.previewURL(for: item) {
                        FilePreview(url: url, maxPixels: 1600)
                    }
                case .files:
                    List(item.filePaths ?? [], id: \.self) { path in
                        Label(URL(fileURLWithPath: path).lastPathComponent, systemImage: "doc")
                            .help(path)
                    }
                }
            }
            Spacer()
        }
        .padding(20)
        .frame(minWidth: 360)
    }
}
