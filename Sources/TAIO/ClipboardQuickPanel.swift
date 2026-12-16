import AppKit
import SwiftUI

@MainActor
final class ClipboardQuickPanelController: NSObject, NSWindowDelegate {
    private weak var store: ClipboardStore?
    private var panel: NSPanel?
    private var localMouseDown: Any?
    private var globalMouseDown: Any?

    init(store: ClipboardStore) {
        self.store = store
    }

    func show() {
        guard let store else { return }
        let size = store.panelLayout == .vertical ? NSSize(width: 420, height: 540) : NSSize(width: 720, height: 320)
        if panel == nil {
            let panel = NSPanel(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.standardWindowButton(.closeButton)?.isHidden = true
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            let content = NSHostingView(rootView: ClipboardQuickPanelView(store: store)
                .environment(\.locale, L10n.current.locale))
            content.safeAreaRegions = []
            panel.contentView = content
            self.panel = panel
            observeOutsideClicks()
        }
        panel?.setContentSize(size)
        panel?.center()
        panel?.makeKeyAndOrderFront(nil)
    }

    // A nonactivating panel can leave the paste target active, so a click in
    // that app need not deactivate us or cause a key-window transition.
    private func observeOutsideClicks() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalMouseDown = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            self?.store?.hideQuickPanel()
        }
        localMouseDown = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            if let self, let panel, !Self.contains(event, in: panel) {
                store?.hideQuickPanel()
            }
            return event
        }
    }

    static func contains(_ event: NSEvent, in panel: NSPanel) -> Bool {
        guard let window = event.window else { return panel.frame.contains(event.locationInWindow) }
        return window === panel || window.parent === panel || window.sheetParent === panel
    }

    func hide() {
        if let localMouseDown { NSEvent.removeMonitor(localMouseDown) }
        if let globalMouseDown { NSEvent.removeMonitor(globalMouseDown) }
        localMouseDown = nil
        globalMouseDown = nil
        // orderOut can synchronously send windowDidResignKey.
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    func windowDidResignKey(_ notification: Notification) { store?.hideQuickPanel() }
    func windowWillClose(_ notification: Notification) { store?.hideQuickPanel() }
}

private struct ClipboardQuickPanelView: View {
    @ObservedObject var store: ClipboardStore
    @State private var search = ""
    @State private var previewID: ClipboardItem.ID?

    private var filtered: [ClipboardItem] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return Array(store.items.prefix(50)) }
        return Array(store.items.lazy.filter { $0.summary.localizedCaseInsensitiveContains(query) }.prefix(50))
    }

    var body: some View {
        let preview = previewID.flatMap { id in store.items.first { $0.id == id } }
        let rows = filtered
        ZStack {
            VStack(spacing: 0) {
                QuickSearchHeader(symbol: "clipboard", prompt: L10n.tr("search.clipboard"), query: $search, close: store.hideQuickPanel) {
                    EmptyView()
                }
                Divider()
                if rows.isEmpty {
                    ToolEmptyState(title: search.isEmpty ? L10n.tr("no.clipboard.history") : L10n.tr("no.matching.entries"), symbol: "clipboard",
                                   message: search.isEmpty ? (store.isMonitoring ? L10n.tr("copy.something.to.find.it.here") : L10n.tr("history.paused")) : L10n.tr("try.another.keyword"))
                } else if store.panelLayout == .horizontal {
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 12) {
                            ForEach(rows) { item in quickCard(item) }
                        }
                        .padding(14)
                    }
                } else {
                    List(rows) { item in quickRow(item) }
                }
            }
            // Keep search and scroll position when returning from a preview.
            .opacity(preview == nil ? 1 : 0)
            .disabled(preview != nil)
            .accessibilityHidden(preview != nil)

            if let preview, let url = store.previewURL(for: preview) {
                expandedImage(preview, url: url)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .onExitCommand {
            if preview != nil { previewID = nil } else { store.hideQuickPanel() }
        }
    }

    private func quickRow(_ item: ClipboardItem) -> some View {
        let url = store.previewURL(for: item)
        return HStack(spacing: 10) {
            HStack(spacing: 10) {
                if let url {
                    thumbnail(url, width: 80, height: 52)
                } else {
                    Image(systemName: item.kind.symbol).frame(width: 20).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.summary).lineLimit(2)
                    Text(item.createdAt, style: .relative).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if item.isFavorite { Image(systemName: "pin.fill").foregroundStyle(.orange) }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { store.chooseFromQuickPanel(item, plainText: item.kind == .text) }
            if url != nil { previewButton(item) }
        }
        .padding(.vertical, 3)
    }

    private func quickCard(_ item: ClipboardItem) -> some View {
        let url = store.previewURL(for: item)
        return Button {
            store.chooseFromQuickPanel(item, plainText: item.kind == .text)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                if let url {
                    thumbnail(url, width: 146, height: 96)
                } else {
                    ToolGlyph(symbol: item.kind.symbol, size: 26)
                    Text(item.summary).lineLimit(4).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                HStack(spacing: 5) {
                    if item.isFavorite { Image(systemName: "pin.fill").foregroundStyle(.orange) }
                    Text(item.createdAt, style: .relative).foregroundStyle(.secondary).lineLimit(1)
                }
                .font(.caption)
                .padding(.trailing, url == nil ? 0 : 24)
            }
            .padding(12)
            .frame(width: 170, height: 150, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .toolSurface()
        .overlay(alignment: .bottomTrailing) {
            if url != nil { previewButton(item).padding(7) }
        }
    }

    private func thumbnail(_ url: URL, width: CGFloat, height: CGFloat) -> some View {
        FilePreview(url: url, maxPixels: Int(width * 2), mode: .thumbnail)
            .frame(width: width, height: height)
            .background(.quaternary.opacity(0.4))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel(L10n.tr("images"))
    }

    private func previewButton(_ item: ClipboardItem) -> some View {
        Button { previewID = item.id } label: {
            Image(systemName: "plus.magnifyingglass").frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.tr("preview.image"))
        .accessibilityLabel(L10n.tr("preview.image"))
    }

    private func expandedImage(_ item: ClipboardItem, url: URL) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button(L10n.tr("collapse"), systemImage: "chevron.left") { previewID = nil }
                    .labelStyle(.iconOnly).help(L10n.tr("collapse"))
                Text(item.summary).font(.headline).lineLimit(1)
                Spacer()
                Button(store.autoPaste ? L10n.tr("copy.and.paste") : L10n.tr("copy")) { store.chooseFromQuickPanel(item) }
                    .buttonStyle(.borderedProminent)
                Button(L10n.tr("close"), systemImage: "xmark.circle.fill", action: store.hideQuickPanel)
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                    .frame(width: 22, height: 22).help(L10n.tr("close"))
            }
            .padding(14)
            Divider()
            FilePreview(url: url, maxPixels: 1440, mode: .expanded)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(12)
        }
    }
}
