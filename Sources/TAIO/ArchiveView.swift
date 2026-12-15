import SwiftUI

struct ArchiveView: View {
    @EnvironmentObject private var store: ArchiveStore
    @State private var showOptions = false
    @State private var dropped: [URL] = []

    var body: some View {
        Group {
            if store.jobs.isEmpty {
                ToolLauncher(heading: "选择归档操作", hint: "支持拖放与批量解压。遇到同名文件会另建目录，保留原文件。") {
                    ToolActionTile(title: "压缩", symbol: "archivebox", detail: "创建 \(store.format.title) 归档") { store.chooseAndCompress() }
                    ToolActionTile(title: "解压", symbol: "arrow.down.doc", detail: "可多选，逐个解压") { store.chooseAndExtract() }
                } options: {
                    ToolOptionRow(title: "归档格式", symbol: "doc.zipper") {
                        ArchiveFormatPicker(store: store).labelsHidden().fixedSize()
                    }
                    Divider().padding(.leading, 44)
                    ToolOptionRow(title: "本次密码", symbol: "lock") {
                        SecureField("加密或解压密码", text: $store.password)
                            .textFieldStyle(.roundedBorder).frame(width: 168)
                            .help("ZIP 使用 AES-256 加密文件内容，文件名仍可见。提交后清空。")
                    }
                    Divider().padding(.leading, 44)
                    ToolOptionRow(title: "保留父文件夹", symbol: "folder") {
                        Toggle("保留父文件夹", isOn: $store.keepParentFolder).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                }
            } else {
                List {
                    Section("最近任务") {
                        ForEach(store.jobs) { job in
                            ArchiveJobRow(job: job)
                        }
                    }
                }.scrollContentBackground(.hidden)
            }
        }
        .navigationTitle("压缩解压")
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
            dropped = urls
            return true
        }
        .confirmationDialog("处理拖入的 \(dropped.count) 个项目", isPresented: Binding(
            get: { !dropped.isEmpty }, set: { if !$0 { dropped = [] } }
        ), presenting: dropped) { files in
            if files.count == 1 || store.format.supportsMultiple {
                Button("压缩为 \(store.format.title)…") { store.chooseCompression(for: files, as: store.format) }
            } else {
                Button("压缩为 ZIP…") { store.compress(items: files) }
            }
            if files.allSatisfy({ !$0.hasDirectoryPath }) {
                Button("解压到…") { store.chooseDestination(for: files) }
            }
        }
        .toolbar {
            if !store.jobs.isEmpty {
                Button("清除已结束任务", systemImage: "clear") { store.clearFinished() }.disabled(!store.jobs.contains { $0.state != .running })
                Button("压缩", systemImage: "archivebox") { store.chooseAndCompress() }
                Button("解压", systemImage: "arrow.down.doc") { store.chooseAndExtract() }
            }
            Button("压缩选项与密码", systemImage: store.password.isEmpty ? "gearshape" : "lock.fill") { showOptions = true }.help("压缩选项与解压密码")
        }
        .sheet(isPresented: $showOptions) {
            ArchiveOptionsView()
                .environmentObject(store)
                .frame(width: 500, height: 500)
        }
    }
}

private struct ArchiveFormatPicker: View {
    @ObservedObject var store: ArchiveStore
    var body: some View {
        Picker("归档格式", selection: $store.format) {
            ForEach(ArchiveFormat.allCases) { format in
                let ready = ArchiveStore.available(format)
                Text(ready ? format.title : format.title + "（未安装）").tag(format).disabled(!ready)
            }
        }
    }
}

struct ArchiveOptionsView: View {
    @EnvironmentObject private var store: ArchiveStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("通用") {
                    ArchiveFormatPicker(store: store)
                    Toggle("保留父文件夹", isOn: $store.keepParentFolder)
                    Picker("压缩等级", selection: $store.compressionLevel) {
                        Text("快速").tag(0)
                        Text("平衡").tag(1)
                        Text("最小体积").tag(2)
                    }
                    .pickerStyle(.segmented)
                }

                Section("加密与解压") {
                    SecureField("本次密码（留空不加密）", text: $store.password)
                    Text("ZIP 使用 AES-256 加密文件内容，文件名仍可见。解压密码也填在这里，任务提交后清空。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if store.format == .sevenZip || store.format == .rar {
                    Section("7Z 与 RAR") {
                        Toggle("固实压缩", isOn: $store.solidCompression).disabled(!store.external7Z || store.format != .sevenZip)
                        HStack {
                            Text("分卷大小")
                            Spacer()
                            TextField("不分卷", value: $store.splitVolumeMB, format: .number.grouping(.never))
                                .frame(width: 78).multilineTextAlignment(.trailing)
                                .accessibilityLabel("分卷大小，单位 MB")
                            Text("MB").foregroundStyle(.secondary)
                            Stepper("分卷大小", value: $store.splitVolumeMB, in: 0...102_400, step: 64).labelsHidden()
                        }.help("填 0 不分卷，也可输入 1 至 102400 MB。")
                    }.disabled(store.format == .sevenZip ? !store.external7Z : !ArchiveStore.available(.rar))
                }
                Section("说明") {
                    Text(store.external7Z ? "已检测到 7-Zip。7Z 加密时隐藏文件名。填 0 不分卷，分卷保存在 .parts 文件夹，解压时只选 .001。" : "普通 7Z 可直接使用。加密或分卷请先运行 brew install sevenzip。创建 RAR 需要 rar。")
                        .font(.caption)
                        .textSelection(.enabled)
                        .foregroundStyle(.secondary)
                }
            }
            .toolForm()
            .navigationTitle("压缩选项")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
    }
}

private struct ArchiveJobRow: View {
    @EnvironmentObject private var store: ArchiveStore
    let job: ArchiveJob

    var body: some View {
        HStack(spacing: 12) {
            stateIcon
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(job.title)
                Text(job.destination.path).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if case let .failed(message) = job.state {
                    Text(message).font(.caption).foregroundStyle(.red).lineLimit(3).help(message).textSelection(.enabled)
                }
            }
            Spacer()
            switch job.state {
            case .running: Button("取消", role: .cancel) { store.cancel(job) }
            case .succeeded: Button("在 Finder 中显示") { store.reveal(job) }
            case .failed, .cancelled: EmptyView()
            }
        }
        .padding(.vertical, 5)
    }

    @ViewBuilder private var stateIcon: some View {
        switch job.state {
        case .running: ProgressView().controlSize(.small)
        case .succeeded: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        case .cancelled: Image(systemName: "xmark.circle").foregroundStyle(.secondary)
        }
    }
}
