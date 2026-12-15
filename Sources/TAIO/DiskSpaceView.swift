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
                    Text("正在扫描文件和文件夹…").font(.headline)
                    Text("大型目录可能需要几分钟；可以随时停止。")
                        .foregroundStyle(.secondary)
                    Button("停止", role: .cancel) { scanner.cancel() }
                }
            } else if let root = scanner.root {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Image(systemName: "folder.fill").foregroundStyle(.blue)
                        Text(root.url.path).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text("占用 \(TAIOFormat.bytes.string(fromByteCount: root.size))").monospacedDigit()
                            .help("硬链接仅计一次。分配空间与移走文件后可释放的空间可能不同。")
                        if scanner.inaccessibleCount > 0 {
                            Label("\(scanner.inaccessibleCount) 项不可访问", systemImage: "lock")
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
                ToolLauncher(heading: "选择分析范围", hint: "按实际占用排序。硬链接只计算一次，受限目录可能无法读取。") {
                    ToolActionTile(title: "选择文件夹", symbol: "folder", detail: "分析指定目录或磁盘") { scanner.chooseAndScan() }
                    ToolActionTile(title: "扫描用户目录", symbol: "house", detail: "查看个人文件占用的空间") {
                        scanner.scan(FileManager.default.homeDirectoryForCurrentUser)
                    }
                } options: {
                    ToolOptionRow(title: "结果视图", symbol: "rectangle.3.group") {
                        Picker("结果视图", selection: $scanner.visualization) {
                            ForEach(DiskVisualization.allCases) { Text($0.title).tag($0) }
                        }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 278)
                    }
                }
            }
        }
        .disabled(scanner.isMoving)
        .overlay { if scanner.isMoving { ProgressView("正在核对文件…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10)) } }
        .navigationTitle("磁盘空间")
        .toolbar {
            Button("垃圾筛选", systemImage: "trash") { TAIOWindowLifecycle.shared.showMainWindow(section: .junk) }
            if scanner.root != nil, !scanner.isScanning {
                Picker("视图", selection: $scanner.visualization) {
                    ForEach(DiskVisualization.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }.pickerStyle(.segmented)
                Button { scanner.chooseAndScan() } label: { Label("扫描", systemImage: "folder.badge.plus") }
                Button { scanner.clearResult() } label: { Label("清除扫描结果", systemImage: "xmark.circle") }
                    .help("释放扫描结果占用的内存，保留磁盘上的文件")
            }
        }
        .alert("磁盘操作失败", isPresented: Binding(
            get: { scanner.errorMessage != nil },
            set: { if !$0 { scanner.dismissError() } }
        )) {
            Button("好") { scanner.dismissError() }
        } message: { Text(scanner.errorMessage ?? "未知错误") }
        .confirmationDialog("将“\(pendingTrash?.name ?? "")”移到废纸篓？", isPresented: Binding(
            get: { pendingTrash != nil }, set: { if !$0 { pendingTrash = nil } }
        ), presenting: pendingTrash) { node in
            Button("移到废纸篓", role: .destructive) {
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
                Text("占用 \(TAIOFormat.bytes.string(fromByteCount: node.size))")
                Text("大小 \(TAIOFormat.bytes.string(fromByteCount: node.logicalSize))").font(.caption).foregroundStyle(.secondary)
            }.monospacedDigit().help(node.sharedLink ? "硬链接共享数据，整个扫描范围内只计算一次占用。" : "大小为逻辑字节数，占用为已分配空间。")
            Button("在 Finder 中显示", action: reveal)
            Button("移到废纸篓", role: .destructive, action: trash)
                .disabled(!node.canTrash).help(node.canTrash ? "移到废纸篓" : "无法完整检查，或属于受保护目录")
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
                    Text(TAIOFormat.bytes.string(fromByteCount: node.size)).foregroundStyle(.secondary).monospacedDigit()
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
