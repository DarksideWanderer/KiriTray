import SwiftUI

struct JunkResults: View {
    @ObservedObject var store: JunkStore
    let index: JunkIndex
    @State private var filter = JunkIndex.Filter()

    private var fileMode: Bool {
        filter.group != nil || filter.risk != nil || !filter.query.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            navigation
            overview
            Divider()
            if index.report.matches == 0 {
                ToolEmptyState(title: L10n.tr("no.matching.files"), symbol: "magnifyingglass",
                               message: L10n.tr("change.filters.or.choose.another.folder")) {
                    Button(L10n.tr("adjust.filters")) { store.clear() }
                }
            } else if fileMode {
                JunkFiles(store: store, index: index, filter: $filter)
            } else if let kind = filter.kind {
                groups(kind)
            } else {
                categories
            }
            Divider()
            HStack {
                if index.report.unreadable > 0 {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                Text(L10n.tr("checked.matched.inaccessible", String(index.report.scanned),
                             String(index.report.matches), String(index.report.unreadable)))
                    .help(L10n.tr("junk.incomplete"))
                Spacer()
                Text(store.days == 0 ? L10n.tr("junk.all.time") : L10n.tr("junk.older", String(store.days)))
                if store.minimumMiB > 0 { Text("≥ \(store.minimumMiB) MiB") }
            }
            .font(.caption).monospacedDigit().foregroundStyle(.secondary).padding(.horizontal, ToolStyle.inset)
            .frame(minHeight: 32)
        }
        .searchable(text: $filter.query, prompt: L10n.tr("search.name.or.path"))
        .onChange(of: filter.query) { filter.page = 0 }
    }

    private var navigation: some View {
        HStack(spacing: 9) {
            if filter.kind == nil && !fileMode {
                Label(store.folder?.lastPathComponent ?? L10n.tr("junk.scan.results"), systemImage: "folder")
                    .font(.headline).help(store.folder?.path ?? L10n.tr("scan.common.folders"))
                Spacer()
                Button(L10n.tr("adjust.filters")) { store.clear() }.controlSize(.small)
            } else {
                Button {
                    if !filter.query.isEmpty { filter.query = "" }
                    else if filter.risk != nil { filter.risk = nil }
                    else if filter.group != nil { filter.group = nil }
                    else { filter.kind = nil }
                    filter.page = 0
                } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel(L10n.tr("junk.back"))
                Button(store.folder?.lastPathComponent ?? L10n.tr("junk.scan.results")) { filter = .init() }
                    .buttonStyle(.link).help(store.folder?.path ?? L10n.tr("scan.common.folders"))
                if let kind = filter.kind {
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    Button(kind.title) { filter = .init(kind: kind) }.buttonStyle(.link)
                }
                if let group = filter.group {
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    Text(group.owner).fontWeight(.medium).truncationMode(.middle).help(group.owner)
                }
                Spacer(minLength: 4)
                if fileMode {
                    Picker(L10n.tr("sort"), selection: $filter.oldestFirst) {
                        Text(L10n.tr("largest")).tag(false)
                        Text(L10n.tr("oldest")).tag(true)
                    }.labelsHidden().fixedSize().onChange(of: filter.oldestFirst) { filter.page = 0 }
                }
            }
        }
        .lineLimit(1).padding(.horizontal, ToolStyle.inset).frame(height: 44)
    }

    private var overview: some View {
        let summary = index.summary(filter)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.tr("junk.detected")).foregroundStyle(.secondary).font(.callout)
                    Text(TAIOFormat.bytes(summary.total.bytes)).font(.title2.weight(.semibold))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(JunkRisk.allCases, id: \.self) { risk in
                    let value = summary.risks[risk, default: JunkSize()]
                    Divider().frame(height: 36)
                    Button {
                        filter.risk = filter.risk == risk ? nil : risk
                        filter.page = 0
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Label {
                                Text(risk.title).foregroundStyle(filter.risk == risk ? Color.accentColor : Color.secondary)
                            } icon: {
                                Image(systemName: risk.icon).foregroundStyle(risk.color)
                            }.font(.callout)
                            HStack(spacing: 5) {
                                Text(TAIOFormat.bytes(value.bytes)).font(.headline)
                                if filter.risk == risk { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(value.count == 0)
                        .help(L10n.tr("junk.filter.by", risk.title, String(value.count)))
                }
            }.lineLimit(1).minimumScaleFactor(0.85).monospacedDigit()
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    ForEach(JunkRisk.allCases, id: \.self) { risk in
                        let bytes = summary.risks[risk]?.bytes ?? 0
                        Rectangle().fill(risk.color.opacity(risk == .protected ? 0.4 : 0.85))
                            .frame(width: geometry.size.width * CGFloat(bytes) / CGFloat(max(1, summary.total.bytes)))
                    }
                }
            }.frame(height: 5).clipShape(Capsule())
            // The split view probes at zero width. An unbounded, fixed-height
            // paragraph there can push both columns outside the window.
            Text(explanation)
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(3).help(explanation)
        }
        .padding(14).toolSurface().padding(.horizontal, ToolStyle.inset).padding(.bottom, 14)
    }

    private var explanation: String {
        if index.report.activityUnavailable { return L10n.tr("junk.unavailable") }
        if !filter.query.isEmpty { return L10n.tr("junk.search.hint") }
        if filter.kind == .residual { return L10n.tr("junk.leftover.hint") }
        if filter.kind == .trash || filter.kind == .system { return L10n.tr("junk.readonly.hint") }
        if filter.risk == .review { return L10n.tr("junk.review.hint") }
        return L10n.tr("junk.legend")
    }

    private var categories: some View {
        let categories = index.report.categories
        let ordered = JunkKind.allCases.filter { categories[$0] != nil }
            .sorted { (categories[$0]?.total.bytes ?? 0) > (categories[$1]?.total.bytes ?? 0) }
        return List(ordered) { kind in
            if let summary = categories[kind] {
                drillRow(title: kind.title, icon: kind.symbol, summary: summary) {
                    filter = .init(kind: kind)
                }
            }
        }.listStyle(.inset)
    }

    private func groups(_ kind: JunkKind) -> some View {
        let groups = index.report.groups.filter { $0.key.kind == kind }
            .sorted { $0.value.total.bytes > $1.value.total.bytes }
        return List(groups, id: \.key) { group, summary in
            drillRow(title: group.owner, icon: "app.dashed", summary: summary) {
                filter = .init(kind: kind, group: group)
            }
        }.listStyle(.inset)
    }

    private func drillRow(title: String, icon: String, summary: JunkSummary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ToolGlyph(symbol: icon, size: 32)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline).lineLimit(1).truncationMode(.middle).help(title)
                    Text(L10n.tr("junk.items", String(summary.total.count))).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if summary.recommended.count > 0 {
                    Label { Text(TAIOFormat.bytes(summary.recommended.bytes)) }
                    icon: { Image(systemName: JunkRisk.recommended.icon).foregroundStyle(.green) }
                        .font(.callout).foregroundStyle(.secondary).help(JunkRisk.recommended.title)
                } else if summary.risks[.review] != nil {
                    Label { Text(JunkRisk.review.title) }
                    icon: { Image(systemName: JunkRisk.review.icon).foregroundStyle(.orange) }
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Label(JunkRisk.protected.title, systemImage: JunkRisk.protected.icon).font(.callout).foregroundStyle(.secondary)
                }
                Text(TAIOFormat.bytes(summary.total.bytes)).fontWeight(.medium).frame(width: 105, alignment: .trailing)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
            }
            .lineLimit(1).monospacedDigit().padding(.vertical, 2).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 44 }
    }
}

private struct JunkFiles: View {
    @ObservedObject var store: JunkStore
    let index: JunkIndex
    @Binding var filter: JunkIndex.Filter
    @State private var loaded: JunkIndex.Filter?
    @State private var page = JunkIndex.Page()
    @State private var error: String?
    @State private var selected = Set<String>()
    @State private var pending: Confirmation?

    private struct Confirmation {
        let selection: JunkIndex.Selection
        let size: JunkSize
        let description: String
    }

    var body: some View {
        let request = filter
        return VStack(spacing: 0) {
            if let error {
                ToolEmptyState(title: L10n.tr("action.failed"), symbol: "exclamationmark.triangle", message: error)
            } else if loaded != filter {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if page.items.isEmpty {
                ToolEmptyState(title: L10n.tr("no.matching.files"), symbol: "magnifyingglass",
                               message: L10n.tr("change.filters.or.choose.another.folder"))
            } else {
                List(page.items) { item in fileRow(item) }.listStyle(.inset)
                Divider()
                controls
            }
        }
        .task(id: request) {
            selected.removeAll()
            pending = nil
            error = nil
            loaded = nil
            do {
                if !request.query.isEmpty { try await Task.sleep(for: .milliseconds(200)) }
                let source = index
                page = try await BackgroundWork.run { try source.page(request) }
                loaded = request
            } catch is CancellationError { }
            catch { self.error = error.localizedDescription }
        }
        .confirmationDialog(L10n.tr("move.selection.to.trash.junkview", String(pending?.size.count ?? 0)),
                            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible, presenting: pending) { confirmation in
            Button(L10n.tr("move.to.trash.diskspaceview"), role: .destructive) {
                store.trash(confirmation.selection, count: confirmation.size.count)
            }
            Button(L10n.tr("cancel"), role: .cancel) { pending = nil }
        } message: { confirmation in
            Text(confirmation.description + "\n" + L10n.tr("junk.confirm", TAIOFormat.bytes(confirmation.size.bytes)))
        }
    }

    private func fileRow(_ item: JunkCandidate) -> some View {
        let risk = item.reason.risk
        return HStack(spacing: 10) {
            Toggle(item.url.lastPathComponent, isOn: Binding(get: { selected.contains(item.id) }, set: { value in
                if value { selected.insert(item.id) } else { selected.remove(item.id) }
            })).labelsHidden().toggleStyle(.checkbox).disabled(risk == .protected)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text(item.url.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }.help(item.path)
            Spacer(minLength: 0)
            Label { Text(item.reason.title) } icon: { Image(systemName: risk.icon).foregroundStyle(risk.color) }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).help(item.reason.title)
            Text(Date(timeIntervalSince1970: Double(item.snapshot.modified)),
                 format: .dateTime.year().month(.twoDigits).day(.twoDigits))
                .font(.caption).foregroundStyle(.secondary).fixedSize()
            Text(TAIOFormat.bytes(item.snapshot.allocated)).monospacedDigit().frame(width: 90, alignment: .trailing)
            Button(L10n.tr("show.in.finder.junkview"), systemImage: "magnifyingglass") {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            }.labelStyle(.iconOnly).buttonStyle(.borderless)
        }.padding(.vertical, 4)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 26 }
    }

    private var controls: some View {
        let checked = page.items.filter { selected.contains($0.id) }
        let size = JunkSize(count: checked.count, bytes: checked.reduce(0) { $0 + $1.snapshot.allocated })
        let recommended = index.summary(filter).recommended
        let selectable = JunkReport.bulkIDs(page.items)
        return HStack(spacing: 9) {
            if page.hasMore || filter.page > 0 {
                Button { filter.page -= 1 } label: { Image(systemName: "chevron.left") }
                    .disabled(filter.page == 0 || !selected.isEmpty).accessibilityLabel(L10n.tr("junk.previous"))
                Text(String(filter.page + 1)).monospacedDigit()
                Button { filter.page += 1 } label: { Image(systemName: "chevron.right") }
                    .disabled(!page.hasMore || !selected.isEmpty).accessibilityLabel(L10n.tr("junk.next"))
            }
            if checked.isEmpty {
                Text(L10n.tr("junk.items", String(page.items.count))).font(.callout).foregroundStyle(.secondary)
                Spacer()
                if !selectable.isEmpty {
                    Button(L10n.tr("junk.select.page")) { selected = selectable }
                }
                if filter.risk == .recommended && filter.query.isEmpty && recommended.count > 0 {
                    Button(L10n.tr("junk.move.recommended", TAIOFormat.bytes(recommended.bytes))) {
                        let scope = filter.group?.owner ?? filter.kind?.title ?? L10n.tr("junk.scan.results")
                        pending = Confirmation(selection: .recommended(filter), size: recommended,
                                               description: L10n.tr("junk.confirm.scope", scope))
                    }.disabled(store.moving)
                }
            } else {
                Text(L10n.tr("selected", String(size.count), TAIOFormat.bytes(size.bytes))).font(.callout)
                Spacer()
                Button(L10n.tr("deselect")) { selected.removeAll() }
                Button(L10n.tr("move.to.trash")) {
                    let names = checked.prefix(3).map(\.url.lastPathComponent).formatted(.list(type: .and).locale(L10n.current.locale))
                    pending = Confirmation(selection: .individual(checked), size: size,
                                           description: names + (checked.count > 3 ? L10n.tr("and.more") : ""))
                }
            }
        }
        .lineLimit(1).padding(.horizontal, ToolStyle.inset).frame(minHeight: 46)
    }
}
