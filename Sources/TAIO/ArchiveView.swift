import SwiftUI

struct ArchiveView: View {
    @EnvironmentObject private var store: ArchiveStore
    @State private var showOptions = false
    @State private var dropped: [URL] = []

    var body: some View {
        Group {
            if store.jobs.isEmpty {
                ToolLauncher(heading: L10n.tr("choose.an.archive.action"), hint: L10n.tr("drop.files.or.extract.in.batches.name.conflicts")) {
                    ToolActionTile(title: L10n.tr("compress"), symbol: "archivebox", detail: L10n.tr("create.a.archive", "\(store.format.title)")) { store.chooseAndCompress() }
                    ToolActionTile(title: L10n.tr("extract"), symbol: "arrow.down.doc", detail: L10n.tr("select.multiple.archives.to.extract.separately")) { store.chooseAndExtract() }
                } options: {
                    ToolOptionRow(title: L10n.tr("format"), symbol: "doc.zipper") {
                        ArchiveFormatPicker(store: store).labelsHidden().fixedSize()
                    }
                    Divider().padding(.leading, 44)
                    ToolOptionRow(title: L10n.tr("one.time.password"), symbol: "lock") {
                        SecureField(L10n.tr("archive.password"), text: $store.password)
                            .textFieldStyle(.roundedBorder).frame(width: 168)
                            .help(L10n.tr("zip.uses.aes.256.for.contents.names.remain"))
                    }
                    Divider().padding(.leading, 44)
                    ToolOptionRow(title: L10n.tr("keep.parent.folder"), symbol: "folder") {
                        Toggle(L10n.tr("keep.parent.folder"), isOn: $store.keepParentFolder).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                }
            } else {
                List {
                    Section(L10n.tr("recent.tasks")) {
                        ForEach(store.jobs) { job in
                            ArchiveJobRow(job: job)
                        }
                    }
                }.scrollContentBackground(.hidden)
            }
        }
        .navigationTitle(L10n.tr("archives"))
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
            dropped = urls
            return true
        }
        .confirmationDialog(L10n.tr("process.dropped", "\(dropped.count)"), isPresented: Binding(
            get: { !dropped.isEmpty }, set: { if !$0 { dropped = [] } }
        ), presenting: dropped) { files in
            if files.count == 1 || store.format.supportsMultiple {
                Button(L10n.tr("compress.as.archiveview", "\(store.format.title)")) { store.chooseCompression(for: files, as: store.format) }
            } else {
                Button(L10n.tr("compress.as.zip.archiveview")) { store.compress(items: files) }
            }
            if files.allSatisfy({ !$0.hasDirectoryPath }) {
                Button(L10n.tr("extract.to")) { store.chooseDestination(for: files) }
            }
        }
        .toolbar {
            if !store.jobs.isEmpty {
                Button(L10n.tr("clear.finished.tasks"), systemImage: "clear") { store.clearFinished() }.disabled(!store.jobs.contains { $0.state != .running })
                Button(L10n.tr("compress"), systemImage: "archivebox") { store.chooseAndCompress() }
                Button(L10n.tr("extract"), systemImage: "arrow.down.doc") { store.chooseAndExtract() }
            }
            Button(L10n.tr("options.and.password"), systemImage: store.password.isEmpty ? "gearshape" : "lock.fill") { showOptions = true }.help(L10n.tr("options.and.extraction.password"))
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
        Picker(L10n.tr("format"), selection: $store.format) {
            ForEach(ArchiveFormat.allCases) { format in
                let ready = ArchiveStore.available(format)
                Text(ready ? format.title : format.title + L10n.tr("not.installed")).tag(format).disabled(!ready)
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
                Section(L10n.tr("general")) {
                    ArchiveFormatPicker(store: store)
                    Toggle(L10n.tr("keep.parent.folder"), isOn: $store.keepParentFolder)
                    Picker(L10n.tr("compression.level"), selection: $store.compressionLevel) {
                        Text(L10n.tr("fast")).tag(0)
                        Text(L10n.tr("balanced")).tag(1)
                        Text(L10n.tr("smallest")).tag(2)
                    }
                    .pickerStyle(.segmented)
                }

                Section(L10n.tr("encryption.and.extraction")) {
                    SecureField(L10n.tr("password.blank.for.none"), text: $store.password)
                    Text(L10n.tr("zip.encrypts.contents.with.aes.256.names.stay"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if store.format == .sevenZip || store.format == .rar {
                    Section(L10n.tr("7z.and.rar")) {
                        Toggle(L10n.tr("solid.archive"), isOn: $store.solidCompression).disabled(!store.external7Z || store.format != .sevenZip)
                        HStack {
                            Text(L10n.tr("part.size"))
                            Spacer()
                            TextField(L10n.tr("do.not.split"), value: $store.splitVolumeMB, format: .number.grouping(.never))
                                .frame(width: 78).multilineTextAlignment(.trailing)
                                .accessibilityLabel(L10n.tr("part.size.in.mb"))
                            Text("MB").foregroundStyle(.secondary)
                            Stepper(L10n.tr("part.size"), value: $store.splitVolumeMB, in: 0...102_400, step: 64).labelsHidden()
                        }.help(L10n.tr("enter.0.to.keep.one.file.or.1"))
                    }.disabled(store.format == .sevenZip ? !store.external7Z : !ArchiveStore.available(.rar))
                }
                Section(L10n.tr("details")) {
                    Text(store.external7Z ? L10n.tr("7.zip.detected.encrypted.7z.hides.names.use") : L10n.tr("standard.7z.is.built.in.for.encryption.or"))
                        .font(.caption)
                        .textSelection(.enabled)
                        .foregroundStyle(.secondary)
                }
            }
            .toolForm()
            .navigationTitle(L10n.tr("archive.options"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L10n.tr("done")) { dismiss() } }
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
            case .running: Button(L10n.tr("cancel"), role: .cancel) { store.cancel(job) }
            case .succeeded: Button(L10n.tr("show.in.finder")) { store.reveal(job) }
            case .failed where job.fileAccessDenied:
                Button(L10n.tr("files.and.folders")) { PermissionCenter.showSettings(for: .filesAndFolders) }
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
