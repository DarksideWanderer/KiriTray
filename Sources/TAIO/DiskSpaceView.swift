import SwiftUI
import QuickLookUI

struct DiskSpaceView: View {
    @EnvironmentObject private var scanner: DiskScanner
    @State private var pendingTrash: DiskNode?

    var body: some View {
        Group {
            if scanner.isScanning {
                VStack(spacing: 18) {
                    ProgressView().controlSize(.large)
                    Text(L10n.tr("scanning.files.and.folders")).font(.headline)
                    Text(L10n.tr("large.folders.can.take.minutes.stop.anytime"))
                        .foregroundStyle(.secondary)
                    Button(L10n.tr("stop"), role: .cancel) { scanner.cancel() }
                }
            } else if let root = scanner.root {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Image(systemName: "folder.fill").foregroundStyle(.blue)
                        Text(root.url.path).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(L10n.tr("used", TAIOFormat.bytes(root.size))).monospacedDigit()
                            .help(L10n.tr("hard.links.count.once.allocated.space.may.differ"))
                        if scanner.inaccessibleCount > 0 {
                            Label(L10n.tr("inaccessible", "\(scanner.inaccessibleCount)"), systemImage: "lock")
                                .foregroundStyle(.secondary).font(.caption)
                        }
                    }
                    .padding(12)
                    .background(.bar)
                    Divider()
                    switch scanner.visualization {
                    case .treemap: TreemapView(root: scanner.selectedNode ?? root, selection: $scanner.selectedNode)
                    case .sunburst: SunburstView(root: scanner.selectedNode ?? root, selection: $scanner.selectedNode)
                    case .outline: DiskOutlineView(root: root, selection: $scanner.selectedNode)
                    }
                    if let selected = scanner.selectedNode {
                        Divider()
                        SelectionBar(node: selected, reveal: { scanner.reveal(selected) }, trash: { pendingTrash = selected })
                    }
                }
            } else {
                ToolLauncher(heading: L10n.tr("select.scope"), hint: L10n.tr("sorted.by.disk.usage.counting.hard.links.once")) {
                    ToolActionTile(title: L10n.tr("choose.folder.diskspaceview"), symbol: "folder", detail: L10n.tr("analyze.a.folder.or.drive")) { scanner.chooseAndScan() }
                    ToolActionTile(title: L10n.tr("scan.home.folder"), symbol: "house", detail: L10n.tr("check.personal.file.usage")) {
                        scanner.scan(FileManager.default.homeDirectoryForCurrentUser)
                    }
                } options: {
                    ToolOptionRow(title: L10n.tr("results.view"), symbol: "rectangle.3.group") {
                        Picker(L10n.tr("results.view"), selection: $scanner.visualization) {
                            ForEach(DiskVisualization.allCases) { Text($0.title).tag($0) }
                        }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 278)
                    }
                }
            }
        }
        .disabled(scanner.isMoving)
        .overlay { if scanner.isMoving { ProgressView(L10n.tr("verifying.files")).padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10)) } }
        .navigationTitle(L10n.tr("disk.space"))
        .toolbar {
            Button(L10n.tr("junk.files"), systemImage: "trash") { TAIOWindowLifecycle.shared.showMainWindow(section: .junk) }
            if scanner.root != nil, !scanner.isScanning {
                Picker(L10n.tr("view"), selection: $scanner.visualization) {
                    ForEach(DiskVisualization.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }.pickerStyle(.segmented)
                Button { scanner.chooseAndScan() } label: { Label(L10n.tr("scan"), systemImage: "folder.badge.plus") }
                Button { scanner.clearResult() } label: { Label(L10n.tr("clear.results"), systemImage: "xmark.circle") }
                    .help(L10n.tr("release.memory.and.keep.files.on.disk"))
            }
        }
        .alert(L10n.tr("disk.operation.failed"), isPresented: Binding(
            get: { scanner.errorMessage != nil },
            set: { if !$0 { scanner.dismissError() } }
        )) {
            if scanner.fileAccessDenied {
                Button(L10n.tr("files.and.folders")) { PermissionCenter.showSettings(for: .filesAndFolders) }
            }
            Button(L10n.tr("ok"), role: .cancel) { scanner.dismissError() }
        } message: { Text(scanner.errorMessage ?? L10n.tr("unknown.error")) }
        .confirmationDialog(L10n.tr("move.to.the.trash", "\(pendingTrash?.name ?? "")"), isPresented: Binding(
            get: { pendingTrash != nil }, set: { if !$0 { pendingTrash = nil } }
        ), presenting: pendingTrash) { node in
            Button(L10n.tr("move.to.trash.diskspaceview"), role: .destructive) {
                scanner.moveToTrash(node) { _ in pendingTrash = nil }
            }
        }
    }
}

private struct SelectionBar: View {
    let node: DiskNode
    let reveal: () -> Void
    let trash: () -> Void

    var body: some View {
        HStack {
            Image(nsImage: NSWorkspace.shared.icon(forFile: node.url.path)).resizable().frame(width: 28, height: 28)
            VStack(alignment: .leading) {
                Text(node.name).lineLimit(1)
                Text(node.url.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing) {
                Text(L10n.tr("used", TAIOFormat.bytes(node.size)))
                Text(L10n.tr("size", TAIOFormat.bytes(node.logicalSize))).font(.caption).foregroundStyle(.secondary)
            }.monospacedDigit().help(node.sharedLink ? L10n.tr("hard.links.share.data.and.count.once.per") : L10n.tr("size.is.logical.bytes.usage.is.allocated.space"))
            Button(L10n.tr("show.in.finder"), action: reveal)
            Button(L10n.tr("move.to.trash.diskspaceview"), role: .destructive, action: trash)
                .disabled(!node.canTrash).help(node.canTrash ? L10n.tr("move.to.trash.diskspaceview") : L10n.tr("protected.or.could.not.be.verified"))
        }
        .padding(10)
    }
}

private struct DiskOutlineView: View {
    let root: DiskNode
    @Binding var selection: DiskNode?

    var body: some View {
        List(selection: Binding(get: { selection?.id }, set: { id in selection = find(id, in: root) })) {
            OutlineGroup(root.children, children: \.children.nonEmpty) { node in
                HStack {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: node.url.path)).resizable().frame(width: 20, height: 20)
                    Text(node.name)
                    Spacer()
                    Text(TAIOFormat.bytes(node.size)).foregroundStyle(.secondary).monospacedDigit()
                }
                .tag(node.id)
            }
        }
    }

    private func find(_ id: UUID?, in node: DiskNode) -> DiskNode? {
        guard let id else { return nil }
        if node.id == id { return node }
        for child in node.children { if let found = find(id, in: child) { return found } }
        return nil
    }
}

private extension Array {
    var nonEmpty: Self? { isEmpty ? nil : self }
}
