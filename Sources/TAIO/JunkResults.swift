import SwiftUI

struct JunkResults: View {
    @ObservedObject var store: JunkStore
    let index: JunkIndex
    @State private var filter = JunkIndex.Filter()

    @State private var listing: JunkIndex.Listing?
    @State private var listingRevision = 0
    @State private var editing = false
    @State private var pending: JunkIndex.Selection?
    @State private var issue: String?
    @State private var retry = 0

    private struct Request: Equatable {
        let filter: JunkIndex.Filter
        let revision: Int
        let retry: Int
    }

    private var fileMode: Bool { filter.showsFiles }
    private var busy: Bool {
        editing || store.moving || issue != nil || listing?.filter != filter || listingRevision != store.revision
    }

    var body: some View {
        let request = Request(filter: filter, revision: store.revision, retry: retry)
        return VStack(spacing: 0) {
            VStack(spacing: 0) {
                navigation
                overview
                Divider()
                content
            }.disabled(editing || store.moving)
            Divider()
            if store.moving {
                HStack {
                    ProgressView(value: Double(store.processed), total: Double(store.planned)).frame(width: 120)
                    Text(L10n.tr("junk.moving", String(store.processed), String(store.planned)))
                        .monospacedDigit()
                    Spacer()
                    Button(L10n.tr("stop")) { store.stop() }
                }.padding(.horizontal, ToolStyle.inset).frame(height: 46)
            } else if let issue {
                HStack {
                    Label(issue, systemImage: "exclamationmark.triangle")
                        .font(.callout).lineLimit(2).help(issue)
                    Spacer()
                    // Reload the actual marks before enabling cleanup. Never replay a move.
                    Button(L10n.tr("retry")) { retry += 1 }
                }.padding(.horizontal, ToolStyle.inset).frame(height: 46)
            } else {
                controls.disabled(busy)
            }
            status
        }
        .searchable(text: Binding(get: { filter.query }, set: { value in
            guard !store.moving && !editing && filter.query != value else { return }
            filter.query = value
            filter.page = 0
        }), prompt: L10n.tr("search.name.or.path"))
        .task(id: request) {
            pending = nil
            let source = index
            do {
                if !request.filter.query.isEmpty && listing?.filter.query != request.filter.query {
                    try await Task.sleep(for: .milliseconds(180))
                }
                let value = try await BackgroundWork.run { try source.listing(request.filter) }
                guard request.filter == filter && request.revision == store.revision else { return }
                listing = value
                listingRevision = request.revision
                issue = nil
                if value.filter.page != filter.page { filter.page = value.filter.page }
            } catch is CancellationError { }
            catch { issue = error.localizedDescription }
        }
        .confirmationDialog(L10n.tr("move.selection.to.trash.junkview", String(pending?.size.count ?? 0)),
                            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible, presenting: pending) { confirmation in
            Button(L10n.tr("move.to.trash.diskspaceview"), role: .destructive) {
                guard confirmation.scope == filter && !busy else { return }
                store.trash(confirmation)
            }
            Button(L10n.tr("cancel"), role: .cancel) { pending = nil }
        } message: { confirmation in
            Text(details(confirmation))
        }
    }

    private func details(_ selection: JunkIndex.Selection) -> String {
        let f = selection.scope
        let scope = [store.folder?.lastPathComponent ?? L10n.tr("junk.scan.results"), f.kind?.title,
                     f.group?.owner, f.risk?.title, f.query.isEmpty ? nil : "“\(f.query)”"]
            .compactMap { $0 }.joined(separator: " › ")
        let action = selection.automatic ? L10n.tr("junk.confirm.scope", scope)
            : L10n.tr("junk.confirm.checked", scope, String(selection.review))
        return action + "\n" + L10n.tr("junk.confirm", TAIOFormat.bytes(selection.size.bytes))
    }

    private func mark(_ checked: Bool?, scope: JunkIndex.Filter, id: Int64? = nil) {
        guard !busy else { return }
        editing = true
        store.notice = nil
        let request = filter
        let source = index
        Task {
            defer { editing = false }
            do {
                let value = try await BackgroundWork.run {
                    try source.mark(checked, in: scope, ids: id.map { [$0] })
                    return try source.listing(request)
                }
                if filter == request { listing = value }
            } catch { issue = error.localizedDescription }
        }
    }

    @ViewBuilder private var content: some View {
        if fileMode {
            if let listing, listing.filter == filter {
                if listing.page.items.isEmpty { empty }
                else { List(listing.page.items) { item in fileRow(item, page: listing.page) }.listStyle(.inset) }
            } else if issue != nil {
                ToolEmptyState(title: L10n.tr("action.failed"), symbol: "exclamationmark.triangle")
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if index.summary(filter).total.count == 0 {
            empty
        } else if let kind = filter.kind {
            groups(kind)
        } else {
            categories
        }
    }

    private var empty: some View {
        ToolEmptyState(title: L10n.tr("no.matching.files"), symbol: "magnifyingglass",
                       message: L10n.tr("change.filters.or.choose.another.folder"))
    }

    private var status: some View {
        HStack {
            if let notice = store.notice {
                Text(notice).help(notice)
                Spacer()
                Button { store.notice = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel(L10n.tr("close"))
            } else {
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
        }.font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            .padding(.horizontal, ToolStyle.inset).frame(height: 29)
    }

    private var controls: some View {
        let choice = listing?.choice ?? .init()
        let plan = listingRevision == store.revision && listing?.filter == filter ? listing?.selection : nil
        let count = listing?.selectable ?? 0
        let hasSelection = choice.selected.count > 0
        return HStack(spacing: 10) {
            if choice.manual {
                Text(L10n.tr("selected", String(choice.selected.count), TAIOFormat.bytes(choice.selected.bytes)))
                    .monospacedDigit()
            } else if let plan {
                Label(L10n.tr("junk.items", String(plan.size.count)), systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            } else if !busy {
                Text(count > 0 ? L10n.tr("junk.select.hint") : L10n.tr("junk.readonly"))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if choice.manual {
                Button(L10n.tr("junk.restore")) { mark(nil, scope: filter) }
            }
            if count > 0 {
                Button(hasSelection ? L10n.tr("deselect") : L10n.tr("junk.select.all")) {
                    mark(!hasSelection, scope: filter)
                }.help(L10n.tr("junk.select.scope"))
            }
            Button(plan?.automatic == true
                   ? L10n.tr("junk.move.recommended", TAIOFormat.bytes(plan?.size.bytes ?? 0))
                   : L10n.tr("move.to.trash")) {
                pending = plan
            }.buttonStyle(.borderedProminent).disabled(plan == nil)
        }
        .lineLimit(1).font(.callout).padding(.horizontal, ToolStyle.inset).frame(height: 46)
    }

    private var pagination: some View {
        HStack(spacing: 6) {
            if listing?.page.hasMore == true || filter.page > 0 {
                Button { filter.page -= 1 } label: { Image(systemName: "chevron.left") }
                    .disabled(filter.page == 0 || busy).accessibilityLabel(L10n.tr("junk.previous"))
                Text(String(filter.page + 1)).monospacedDigit()
                Button { filter.page += 1 } label: { Image(systemName: "chevron.right") }
                    .disabled(listing?.page.hasMore != true || busy).accessibilityLabel(L10n.tr("junk.next"))
            }
        }.fixedSize()
    }

    private func check(_ title: String, scope: JunkIndex.Filter, summary: JunkSummary,
                       choice: JunkIndex.Choice) -> some View {
        let count = summary.selectable.count
        // Two endpoints give SwiftUI a native mixed-state checkbox for a partially selected group.
        let values = [choice.selected.count > 0, count > 0 && choice.selected.count == count]
        let bindings = values.map { state in
            Binding(get: { state }, set: { value in mark(value, scope: scope) })
        }
        return Toggle(title, sources: bindings, isOn: \.self)
            .labelsHidden().toggleStyle(.checkbox).disabled(count == 0 || busy)
            .help(count == 0 ? L10n.tr("junk.readonly") : L10n.tr("junk.select.scope"))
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
                    pagination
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
                    }.buttonStyle(.plain).disabled(value.count == 0 && filter.risk != risk)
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
        let ordered = JunkKind.allCases.filter { (categories[$0]?.total.count ?? 0) > 0 }
            .sorted { (categories[$0]?.total.bytes ?? 0) > (categories[$1]?.total.bytes ?? 0) }
        return List(ordered) { kind in
            if let summary = categories[kind] {
                drillRow(title: kind.title, icon: kind.symbol, summary: summary,
                         scope: .init(kind: kind), choice: listing?.categories[kind] ?? .init()) {
                    filter = .init(kind: kind)
                }
            }
        }.listStyle(.inset)
    }

    private func groups(_ kind: JunkKind) -> some View {
        let groups = index.report.groups.filter { $0.key.kind == kind && $0.value.total.count > 0 }
            .sorted { $0.value.total.bytes > $1.value.total.bytes }
        return List(groups, id: \.key) { group, summary in
            drillRow(title: group.owner, icon: "app.dashed", summary: summary,
                     scope: .init(kind: kind, group: group), choice: listing?.groups[group] ?? .init()) {
                filter = .init(kind: kind, group: group)
            }
        }.listStyle(.inset)
    }

    private func drillRow(title: String, icon: String, summary: JunkSummary,
                          scope: JunkIndex.Filter, choice: JunkIndex.Choice, action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            check(title, scope: scope, summary: summary, choice: choice)
            Button(action: action) {
                HStack(spacing: 12) {
                    ToolGlyph(symbol: icon, size: 32)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.headline).lineLimit(1).truncationMode(.middle).help(title)
                        Text(L10n.tr("junk.items", String(summary.total.count))).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if choice.selected.count > 0 {
                        Label(TAIOFormat.bytes(choice.selected.bytes), systemImage: "checkmark.square.fill")
                            .font(.callout).foregroundStyle(Color.accentColor)
                    } else if summary.recommended.count > 0 && listing?.choice.manual != true {
                        Label { Text(TAIOFormat.bytes(summary.recommended.bytes)) }
                        icon: { Image(systemName: JunkRisk.recommended.icon).foregroundStyle(.green) }
                            .font(.callout).foregroundStyle(.secondary).help(JunkRisk.recommended.title)
                    } else if summary.selectable.count == 0 {
                        Label(JunkRisk.protected.title, systemImage: JunkRisk.protected.icon)
                            .font(.callout).foregroundStyle(.secondary)
                    } else if (summary.risks[.review]?.count ?? 0) > 0 {
                        Label { Text(JunkRisk.review.title) }
                        icon: { Image(systemName: JunkRisk.review.icon).foregroundStyle(.orange) }
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Text(TAIOFormat.bytes(summary.total.bytes)).fontWeight(.medium).frame(width: 105, alignment: .trailing)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                }
                .lineLimit(1).monospacedDigit().padding(.vertical, 2).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        .alignmentGuide(.listRowSeparatorLeading) { _ in 68 }
    }

    private func fileRow(_ item: JunkCandidate, page: JunkIndex.Page) -> some View {
        let risk = item.reason.risk
        return HStack(spacing: 10) {
            Toggle(item.url.lastPathComponent, isOn: Binding(get: { page.checked.contains(item.rowID) }, set: { value in
                mark(value, scope: filter, id: item.rowID)
            })).labelsHidden().toggleStyle(.checkbox).disabled(risk == .protected || busy)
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
}
