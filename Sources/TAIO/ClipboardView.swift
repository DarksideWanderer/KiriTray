import SwiftUI

struct ClipboardView: View {
    private enum Pane: String, CaseIterable, Identifiable {
        case history, phrases, stack, settings
        var id: String { rawValue }
        var title: String { switch self { case .history: L10n.tr("history"); case .phrases: L10n.tr("snippets"); case .stack: L10n.tr("stack"); case .settings: L10n.tr("settings") } }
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
            Picker(L10n.tr("page"), selection: $pane) {
                ForEach(Pane.allCases) { Text($0.title).tag($0) }
            }.toolPagePicker()
            Divider()
            switch pane {
            case .history: historyContent.searchable(text: $search, prompt: L10n.tr("search.clipboard"))
            case .phrases: PhraseLibraryView()
            case .stack: ClipboardStackView()
            case .settings: ClipboardSettingsView()
            }
        }
        .scrollContentBackground(.hidden)
        .navigationTitle(AppSection.clipboard.title)
        .toolbar {
            ToolbarItemGroup {
                Button { store.showQuickPanel() } label: { Label(L10n.tr("open.quick.panel"), systemImage: "rectangle.on.rectangle") }
                if pane == .history {
                    Picker(L10n.tr("type"), selection: $kind) {
                        Text(L10n.tr("all")).tag(nil as ClipboardKind?)
                        ForEach(ClipboardKind.allCases, id: \.self) { Text($0.title).tag($0 as ClipboardKind?) }
                    }
                    .frame(width: 100)
                    Button { store.isMonitoring.toggle() } label: {
                        Label(store.isMonitoring ? L10n.tr("pause") : L10n.tr("resume"), systemImage: store.isMonitoring ? "pause" : "play")
                    }.help(store.isMonitoring ? L10n.tr("pause.history") : L10n.tr("resume.history"))
                    Menu {
                        Toggle(L10n.tr("record.to.stack"), isOn: $store.stackMode)
                        Divider()
                        Button(L10n.tr("clear.non.favorites"), role: .destructive) { confirmClear = true }
                    } label: { Label(L10n.tr("more"), systemImage: "ellipsis.circle") }
                }
            }
        }
        .alert(L10n.tr("clipboard"), isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button(L10n.tr("ok")) { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
        .confirmationDialog(L10n.tr("clear.all.non.favorite.clipboard.entries"), isPresented: $confirmClear) {
            Button(L10n.tr("clear.clipboardview"), role: .destructive) { store.clearNonFavorites() }
        }
    }

    @ViewBuilder private var historyContent: some View {
        let rows = filtered
        if !rows.isEmpty {
            historyView(rows)
        } else if !search.isEmpty || kind != nil {
            ToolEmptyState(title: L10n.tr("no.matching.entries"), symbol: "magnifyingglass",
                           message: L10n.tr("try.another.keyword.or.clear.the.search.and")) {
                Button(L10n.tr("clear.filters")) { search = ""; kind = nil }
            }
        } else if !store.isMonitoring {
            ToolEmptyState(title: L10n.tr("history.paused.clipboardview"), symbol: "pause",
                           message: L10n.tr("only.new.copies.are.recorded.after.resuming")) {
                Button(L10n.tr("resume.recording")) { store.isMonitoring = true }.buttonStyle(.borderedProminent)
            }
        } else if store.stackMode {
            ToolEmptyState(title: L10n.tr("recording.to.stack"), symbol: "square.stack.3d.up",
                           message: L10n.tr("new.copies.go.to.the.stack.turn.it")) {
                Button(L10n.tr("view.stack")) { pane = .stack }
                Button(L10n.tr("disable.stack.mode")) { store.stackMode = false }
            }
        } else {
            ToolEmptyState(title: L10n.tr("no.clipboard.history"), symbol: "clipboard",
                           message: L10n.tr("copy.text.links.images.or.files.and.press")) {
                Button(L10n.tr("history.settings")) { pane = .settings }
            }
        }
    }

    private func historyView(_ rows: [ClipboardItem]) -> some View {
        HSplitView {
            List(rows, selection: $selection) { item in
                ClipboardRow(item: item)
                    .tag(item.id)
                    .contextMenu {
                        Button(L10n.tr("copy")) { store.restore(item) }
                        if item.kind == .text { Button(L10n.tr("copy.as.plain.text")) { store.restore(item, plainText: true) } }
                        Button(item.isFavorite ? L10n.tr("unfavorite") : L10n.tr("favorite")) { store.toggleFavorite(item) }
                        Divider()
                        Button(L10n.tr("delete"), role: .destructive) { store.delete(item) }
                    }
            }
            .frame(minWidth: 280, idealWidth: 360, maxHeight: .infinity)

            Group {
                if let item = rows.first(where: { $0.id == selection }) {
                    ClipboardDetail(item: item)
                } else {
                    ToolEmptyState(title: L10n.tr("select.a.clipboard.entry"), symbol: "clipboard")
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
                ToolEmptyState(title: L10n.tr("no.snippets.yet"), symbol: "text.quote", message: L10n.tr("save.frequently.used.text.for.quick.copying")) {
                    Button(L10n.tr("new.snippet")) { newPhrase() }.buttonStyle(.borderedProminent)
                }
            } else {
                library
            }
        }
        .toolbar {
            Button { newPhrase() } label: { Label(L10n.tr("new.snippet.clipboardview"), systemImage: "plus") }
        }
        .sheet(isPresented: $showEditor) {
            VStack(alignment: .leading, spacing: 14) {
                Text(editingID == nil ? L10n.tr("new.snippet.clipboardview") : L10n.tr("edit.snippet")).font(.headline)
                TextField(L10n.tr("title"), text: $title)
                TextEditor(text: $content)
                    .font(.body)
                    .frame(minHeight: 180)
                    .overlay { RoundedRectangle(cornerRadius: 8).stroke(.separator.opacity(0.4)) }
                HStack {
                    Spacer()
                    Button(L10n.tr("cancel")) { showEditor = false }.keyboardShortcut(.cancelAction)
                    Button(L10n.tr("save")) {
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
                    Button(L10n.tr("copy")) { store.copyPhrase(phrase) }
                    Button(L10n.tr("edit")) { edit(phrase) }
                    Divider()
                    Button(L10n.tr("delete"), role: .destructive) { store.deletePhrase(phrase) }
                }
            }
            .frame(minWidth: 280, idealWidth: 330)

            Group {
                if let phrase = selectedPhrase {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            Text(phrase.title).font(.title2.bold())
                            Spacer()
                            Button(L10n.tr("copy.and.paste")) { store.copyPhrase(phrase) }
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
                    ToolEmptyState(title: L10n.tr("select.or.create.a.snippet"), symbol: "text.quote")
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
                Toggle(L10n.tr("record.to.stack"), isOn: $store.stackMode).toggleStyle(.switch)
                Spacer()
                Button(L10n.tr("paste.next")) { store.pasteNextStackItem() }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.stackItems.isEmpty)
                Button(L10n.tr("clear")) { store.clearStack() }
                    .disabled(store.stackItems.isEmpty)
            }
            .padding(12)
            Divider()
            List(store.stackItems) { item in
                HStack {
                    Image(systemName: item.kind.symbol)
                    Text(item.summary).lineLimit(2)
                    Spacer()
                    Button(L10n.tr("paste")) {
                        if store.restore(item) { store.removeFromStack(item) }
                    }
                    Button { store.removeFromStack(item) } label: { Image(systemName: "trash") }
                }
            }
            .overlay {
                if store.stackItems.isEmpty {
                    ToolEmptyState(title: L10n.tr("stack.empty"), symbol: "square.stack.3d.up",
                                   message: store.stackMode ? L10n.tr("copy.several.items.and.paste.them.in.sequence") : L10n.tr("enable.record.to.stack.to.collect.copies.here"))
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
                title: L10n.tr("automatic.paste.requires.accessibility.access"),
                detail: L10n.tr("taio.sends.command.v.once.when.you.choose"), inset: false
            )

            Section(L10n.tr("behavior")) {
                Text(store.quickPanelShortcutStatus)
                    .font(.callout)
                Toggle(L10n.tr("paste.automatically.after.restoring"), isOn: $store.autoPaste)
                Picker(L10n.tr("quick.panel.layout"), selection: $store.panelLayout) {
                    ForEach(ClipboardPanelLayout.allCases) { Text($0.title).tag($0) }
                }
                Stepper(L10n.tr("keep.history.for", "\(store.retentionDays == 0 ? L10n.tr("forever") : L10n.tr("duration.days", "\(store.retentionDays)"))"), value: $store.retentionDays, in: 0...365, step: 1)
                Stepper(L10n.tr("non.favorite.limit", "\(store.historyLimit)"), value: $store.historyLimit, in: 50...2_000, step: 50)
                Toggle(L10n.tr("ignore.consecutive.duplicates"), isOn: $store.ignoresDuplicates)
            }

            Section(L10n.tr("privacy.exclusions")) {
                Text(L10n.tr("copies.from.foreground.apps.with.these.bundle.ids"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(Array(store.excludedBundleIdentifiers).sorted(), id: \.self) { identifier in
                    HStack {
                        Text(identifier).font(.system(.caption, design: .monospaced))
                        Spacer()
                        Button(L10n.tr("remove"), role: .destructive) { store.excludedBundleIdentifiers.remove(identifier) }
                    }
                }
                HStack {
                    TextField(L10n.tr("enter.bundle.id"), text: $excludedApp)
                        .textFieldStyle(.roundedBorder)
                    Button(L10n.tr("add")) {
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
                Button(item.isFavorite ? L10n.tr("unfavorite") : L10n.tr("favorite")) { store.toggleFavorite(item) }
                Button(L10n.tr("copy")) { store.restore(item) }.buttonStyle(.borderedProminent)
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
