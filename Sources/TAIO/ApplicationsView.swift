import SwiftUI

struct ApplicationsView: View {
    @EnvironmentObject private var store: ApplicationsStore
    @State private var selectedApplication: InstalledApplication?
    @State private var search = ""
    @State private var confirmUninstall = false
    @State private var operationError: String?

    private var filtered: [InstalledApplication] {
        search.isEmpty ? store.applications : store.applications.filter {
            $0.name.localizedCaseInsensitiveContains(search) || $0.bundleIdentifier.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let folder = store.extraDirectory {
                HStack {
                    Label(folder.path, systemImage: "folder").lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("仅扫描默认目录") { store.includeDirectory(nil) }.disabled(store.isLoading)
                }.padding(12)
                Divider()
            }
            if let error = store.discoveryError {
                ToolEmptyState(title: "未能读取应用目录", symbol: "exclamationmark.triangle", message: error) {
                    Button("重试") { store.refresh() }
                    Button("选择目录…") { store.chooseDirectory() }
                }
            } else if store.applications.isEmpty && store.isRefreshing {
                ProgressView("正在查找应用…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.applications.isEmpty {
                ToolEmptyState(title: "未找到应用", symbol: "app.badge",
                               message: "可选择外置磁盘或其他安装目录，和默认应用目录一起扫描。") {
                    Button("刷新") { store.refresh() }
                    Button("选择目录…") { store.chooseDirectory() }.buttonStyle(.borderedProminent)
                }
            } else if filtered.isEmpty {
                ToolEmptyState(title: "没有匹配的应用", symbol: "magnifyingglass",
                               message: "可以按应用名称或标识符查找。") {
                    Button("清除搜索") { search = "" }
                }
            } else {
                applicationList
            }
        }
        .onChange(of: store.applications) { _, apps in
            if let selectedApplication, !apps.contains(where: { $0.id == selectedApplication.id }) {
                self.selectedApplication = nil
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .scrollContentBackground(.hidden)
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle("应用管理")
        .searchable(text: $search, prompt: "搜索应用")
        .toolbar {
            Button("添加扫描目录", systemImage: "folder.badge.plus") { store.chooseDirectory() }
                .disabled(store.isLoading)
            Button { store.refresh() } label: { Label("刷新", systemImage: "arrow.clockwise") }
                .disabled(store.isRefreshing || store.isMoving)
        }
        .onChange(of: selectedApplication) { _, app in
            if let app { store.analyze(app) } else { store.clearAnalysis() }
        }
        .confirmationDialog("卸载“\(selectedApplication?.name ?? "")”？", isPresented: $confirmUninstall) {
            Button("将所选项目移到废纸篓", role: .destructive) {
                guard let app = selectedApplication else { return }
                store.uninstall(app) { error in
                    operationError = error?.localizedDescription
                    if !store.applications.contains(where: { $0.id == app.id }), selectedApplication?.id == app.id { selectedApplication = nil }
                }
            }
        } message: {
            Text("将移动 \(store.selectedIDs.count) 项，清倒前可从废纸篓恢复。请检查共享文件是否仍被其他应用或版本使用。")
        }
        .alert("卸载失败", isPresented: Binding(get: { operationError != nil }, set: { if !$0 { operationError = nil } })) {
            Button("好") { operationError = nil }
        } message: { Text(operationError ?? "") }
    }

    private var applicationList: some View {
        HSplitView {
            List(filtered, selection: $selectedApplication) { app in
                HStack(spacing: 10) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path)).resizable().frame(width: 38, height: 38)
                    VStack(alignment: .leading) {
                        Text(app.name)
                        if store.hasOtherInstall(app) {
                            Text(app.url.path).font(.caption2).lineLimit(1).truncationMode(.middle).help(app.url.path)
                        }
                        Text("\(app.version) · \(app.bundleIdentifier)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .tag(app)
            }
            .listStyle(.inset(alternatesRowBackgrounds: false))
            .frame(minWidth: 280, idealWidth: 330, maxHeight: .infinity)

            Group {
                if let app = selectedApplication {
                    ApplicationDetail(application: app, confirmUninstall: $confirmUninstall)
                } else {
                    ToolEmptyState(title: "选择一个应用", symbol: "app.badge")
                }
            }
            .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        }

    }
}

private struct ApplicationDetail: View {
    @EnvironmentObject private var store: ApplicationsStore
    let application: InstalledApplication
    @Binding var confirmUninstall: Bool

    private var selectedSize: Int64 {
        store.relatedFiles.filter { store.selectedIDs.contains($0.id) }.reduce(0) { $0 + $1.size }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: application.url.path)).resizable().frame(width: 58, height: 58)
                VStack(alignment: .leading) {
                    Text(application.name).font(.title2.bold())
                    Text(application.url.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                if store.isAnalyzing { ProgressView() }
            }
            .padding(18)
            Divider()
            if !store.skippedLocations.isEmpty {
                Label("未能检查的目录：" + store.skippedLocations.joined(separator: "、"), systemImage: "exclamationmark.triangle")
                    .font(.callout).textSelection(.enabled).padding(10)
            }
            if let error = store.errorMessage {
                ToolEmptyState(title: "分析失败", symbol: "exclamationmark.triangle", message: error)
            } else if store.relatedFiles.isEmpty, !store.isAnalyzing {
                ToolEmptyState(title: "没有找到关联文件", symbol: "doc.text.magnifyingglass")
            } else {
                List {
                    ForEach(RelatedFileCategory.allCases, id: \.self) { category in
                        let files = store.relatedFiles.filter { $0.category == category }
                        if !files.isEmpty {
                            Section(category.rawValue) {
                                ForEach(files) { file in
                                    Toggle(isOn: Binding(
                                        get: { store.selectedIDs.contains(file.id) },
                                        set: { value in if value { store.selectedIDs.insert(file.id) } else { store.selectedIDs.remove(file.id) } }
                                    )) {
                                        HStack {
                                            Image(nsImage: NSWorkspace.shared.icon(forFile: file.url.path)).resizable().frame(width: 24, height: 24)
                                            VStack(alignment: .leading) {
                                                Text(file.url.lastPathComponent)
                                                Text(file.url.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                            }
                                            Spacer()
                                            Text(file.reason(for: application, multipleInstalls: store.hasOtherInstall(application)))
                                                .font(.caption).foregroundStyle(file.confidence < 90 ? Color.orange : Color.secondary)
                                                .lineLimit(1)
                                            Text(TAIOFormat.bytes.string(fromByteCount: file.size)).foregroundStyle(.secondary).monospacedDigit()
                                        }
                                    }
                                    .disabled(file.snapshot == nil || store.isMoving)
                                    .help(file.url.path)
                                    .contextMenu {
                                        Button("在 Finder 中显示") {
                                            NSWorkspace.shared.activateFileViewerSelecting([file.url])
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Divider()
            HStack {
                Text("已选择 \(store.selectedIDs.count) 项，\(TAIOFormat.bytes.string(fromByteCount: selectedSize))")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([application.url]) }
                Button("重新分析") { store.analyze(application) }.disabled(store.isLoading)
                Button("移到废纸篓…", role: .destructive) { confirmUninstall = true }
                    .disabled(store.selectedIDs.isEmpty || store.isLoading || store.analyzedApplicationID != application.id)
            }
            .padding(12)
        }
    }
}
