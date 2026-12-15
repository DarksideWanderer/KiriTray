import AppKit
import CryptoKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct NewFileTemplate: Identifiable, Hashable {
    let id: String
    let title: String
    let fileName: String
    let symbol: String
    let contents: Data?
    let customURL: URL?

    static let builtIns: [NewFileTemplate] = [
        NewFileTemplate(id: "txt", title: L10n.tr("plain.text"), fileName: L10n.tr("untitled") + ".txt", symbol: "doc.text", contents: Data(), customURL: nil),
        NewFileTemplate(id: "md", title: "Markdown", fileName: L10n.tr("untitled") + ".md", symbol: "doc.richtext", contents: Data(L10n.tr("template.markdown").utf8), customURL: nil),
        NewFileTemplate(id: "json", title: "JSON", fileName: L10n.tr("untitled") + ".json", symbol: "curlybraces", contents: Data("{\n  \n}\n".utf8), customURL: nil),
        NewFileTemplate(id: "csv", title: L10n.tr("csv.table"), fileName: L10n.tr("untitled") + ".csv", symbol: "tablecells", contents: Data(L10n.tr("template.csv").utf8), customURL: nil),
        NewFileTemplate(id: "html", title: "HTML", fileName: L10n.tr("untitled") + ".html", symbol: "chevron.left.forwardslash.chevron.right", contents: Data("<!doctype html>\n<html lang=\"\(L10n.current.language)\">\n<head><meta charset=\"utf-8\"><title>TAIO</title></head>\n<body>\n\n</body>\n</html>\n".utf8), customURL: nil),
        NewFileTemplate(id: "rtf", title: L10n.tr("rtf.document"), fileName: L10n.tr("untitled") + ".rtf", symbol: "doc.richtext", contents: Data("{\\rtf1\\ansi\\deff0 {\\fonttbl {\\f0 Helvetica;}}\\f0\\fs24 }".utf8), customURL: nil),
        NewFileTemplate(id: "swift", title: L10n.tr("swift.source"), fileName: L10n.tr("untitled") + ".swift", symbol: "swift", contents: Data("import Foundation\n\n".utf8), customURL: nil),
        NewFileTemplate(id: "py", title: L10n.tr("python.source"), fileName: L10n.tr("untitled") + ".py", symbol: "chevron.left.forwardslash.chevron.right", contents: Data("#!/usr/bin/env python3\n\n".utf8), customURL: nil),
        NewFileTemplate(id: "sh", title: L10n.tr("shell.script"), fileName: L10n.tr("untitled") + ".sh", symbol: "terminal", contents: Data("#!/bin/zsh\nset -euo pipefail\n\n".utf8), customURL: nil)
    ]
}

struct FinderCommonDirectory: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var path: String
    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
}

@MainActor
final class FinderToolsStore: ObservableObject {
    @Published var items: [URL] = []
    @Published var hashes: [(String, String)] = []
    @Published private(set) var customTemplates: [NewFileTemplate] = []
    @Published private(set) var commonDirectories: [FinderCommonDirectory] = []
    @Published var isWorking = false
    @Published var errorMessage: String?

    var onSelectedDirectory: ((URL) -> Void)?
    var onCommonDirectoriesChanged: (() -> Void)?

    private let directoriesKey = "TAIO.Finder.commonDirectories"
    private let templatesFolderName = "TAIO/FileTemplates"

    init() {
        if let data = UserDefaults.standard.data(forKey: directoriesKey),
           let saved = try? JSONDecoder().decode([FinderCommonDirectory].self, from: data) {
            commonDirectories = saved
        }
        refreshCustomTemplates()
    }

    var allTemplates: [NewFileTemplate] { NewFileTemplate.builtIns + customTemplates }

    func chooseItems() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = L10n.tr("choose")
        guard panel.runModal() == .OK else { return }
        items = panel.urls
        hashes = []
    }

    func createEmptyFile() {
        createFile(from: NewFileTemplate.builtIns[0])
    }

    func createFile(from template: NewFileTemplate) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = template.fileName
        panel.prompt = L10n.tr("new")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if let customURL = template.customURL {
                try FileManager.default.copyItem(at: customURL, to: url)
            } else {
                try (template.contents ?? Data()).write(to: url, options: .withoutOverwriting)
            }
            items = [url]
        } catch { errorMessage = error.localizedDescription }
    }

    func importCustomTemplate() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = L10n.tr("import.template")
        guard panel.runModal() == .OK else { return }
        do {
            let folder = try templatesFolder()
            for source in panel.urls {
                let destination = folder.appending(path: source.lastPathComponent)
                if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
                try FileManager.default.copyItem(at: source, to: destination)
            }
            refreshCustomTemplates()
        } catch { errorMessage = error.localizedDescription }
    }

    func removeCustomTemplate(_ template: NewFileTemplate) {
        guard let url = template.customURL else { return }
        try? FileManager.default.removeItem(at: url)
        refreshCustomTemplates()
    }

    func addCommonDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.tr("add.favorite.folder")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        onSelectedDirectory?(url)
        guard !commonDirectories.contains(where: { $0.path == url.path }) else { return }
        commonDirectories.append(FinderCommonDirectory(id: UUID(), name: url.lastPathComponent, path: url.path))
        persistCommonDirectories()
    }

    func addCommonDirectory(_ url: URL) {
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            errorMessage = L10n.tr("select.an.actual.folder"); return
        }
        guard !commonDirectories.contains(where: { $0.path == url.path }) else { return }
        commonDirectories.append(FinderCommonDirectory(id: UUID(), name: url.lastPathComponent, path: url.path))
        persistCommonDirectories()
    }

    func removeCommonDirectory(_ directory: FinderCommonDirectory) {
        commonDirectories.removeAll { $0.id == directory.id }
        persistCommonDirectories()
    }

    func openCommonDirectory(_ directory: FinderCommonDirectory) {
        NSWorkspace.shared.open(directory.url)
    }

    func copyOrMoveToCommonDirectory(_ directory: FinderCommonDirectory, move: Bool) {
        copyOrMove(to: directory.url, move: move)
    }

    func copyPaths() {
        let value = items.map(\.path).joined(separator: "\n")
        copyText(value)
    }

    func copyFileNames() {
        copyText(items.map(\.lastPathComponent).joined(separator: "\n"))
    }

    func copyFileURLs() {
        copyText(items.map(\.absoluteString).joined(separator: "\n"))
    }

    func copyMarkdownLinks() {
        let value = items.map { "- [\($0.lastPathComponent)](\($0.absoluteString))" }.joined(separator: "\n")
        copyText(value)
    }

    private func copyText(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    func reveal() { NSWorkspace.shared.activateFileViewerSelecting(items) }

    func openInTerminal() {
        guard let item = items.first else { return }
        let directory = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            ? item : item.deletingLastPathComponent()
        run("/usr/bin/open", arguments: ["-a", "Terminal", directory.path])
    }

    func openWithApplication() {
        guard !items.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType("com.apple.application-bundle")!]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.prompt = L10n.tr("open.with")
        guard panel.runModal() == .OK, let application = panel.url else { return }
        NSWorkspace.shared.open(items, withApplicationAt: application, configuration: .init()) { [weak self] _, error in
            Task { @MainActor in self?.errorMessage = error?.localizedDescription }
        }
    }

    func toggleHidden() {
        do {
            for item in items {
                var values = URLResourceValues()
                values.isHidden = !(try item.resourceValues(forKeys: [.isHiddenKey]).isHidden ?? false)
                var mutable = item
                try mutable.setResourceValues(values)
            }
        } catch { errorMessage = error.localizedDescription }
    }

    func copyOrMove(move: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = move ? L10n.tr("move.here") : L10n.tr("copy.here")
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        copyOrMove(to: destination, move: move)
    }

    func copyOrMove(to destination: URL, move: Bool) {
        do {
            for item in items {
                let target = destination.appending(path: item.lastPathComponent)
                if move { try FileManager.default.moveItem(at: item, to: target) }
                else { try FileManager.default.copyItem(at: item, to: target) }
            }
            if move { items = [] }
        } catch { errorMessage = error.localizedDescription }
    }

    func chooseArchiveDestination() -> URL? {
        guard !items.isEmpty else { return nil }
        let save = NSSavePanel()
        save.nameFieldStringValue = (items.count == 1 ? items[0].deletingPathExtension().lastPathComponent : L10n.tr("taio.archive")) + ".zip"
        save.allowedContentTypes = [.zip]
        save.prompt = L10n.tr("compress")
        return save.runModal() == .OK ? save.url : nil
    }

    func calculateHashes() {
        guard let file = items.first,
              (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            errorMessage = L10n.tr("select.a.regular.file")
            return
        }
        isWorking = true
        hashes = []
        Task.detached {
            do {
                let result = try Self.hashes(for: file)
                await MainActor.run { self.hashes = result; self.isWorking = false }
            } catch {
                await MainActor.run { self.errorMessage = error.localizedDescription; self.isWorking = false }
            }
        }
    }

    func convertFirstImage(to type: UTType) {
        guard let source = items.first,
              let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil),
              CGImageSourceGetCount(imageSource) > 0 else {
            errorMessage = L10n.tr("select.a.readable.image")
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = source.deletingPathExtension().lastPathComponent + "." + (type.preferredFilenameExtension ?? "png")
        panel.prompt = L10n.tr("convert")
        guard panel.runModal() == .OK, let destinationURL = panel.url,
              let destination = CGImageDestinationCreateWithURL(destinationURL as CFURL, type.identifier as CFString, 1, nil) else { return }
        let properties: [CFString: Any] = type == .jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.9] : [:]
        CGImageDestinationAddImageFromSource(destination, imageSource, 0, properties as CFDictionary)
        if !CGImageDestinationFinalize(destination) { errorMessage = L10n.tr("image.conversion.failed") }
    }

    func setFolderIcon() {
        guard let folder = items.first,
              (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            errorMessage = L10n.tr("select.a.folder.first")
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image]
        panel.prompt = L10n.tr("set.as.icon")
        guard panel.runModal() == .OK, let url = panel.url, let image = NSImage(contentsOf: url) else { return }
        if !NSWorkspace.shared.setIcon(image, forFile: folder.path, options: []) { errorMessage = L10n.tr("cannot.set.folder.icon") }
    }

    func resetFolderIcon() {
        guard let folder = items.first else { return }
        if !NSWorkspace.shared.setIcon(nil, forFile: folder.path, options: []) { errorMessage = L10n.tr("cannot.restore.folder.icon") }
    }

    private func templatesFolder() throws -> URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: templatesFolderName, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func refreshCustomTemplates() {
        guard let folder = try? templatesFolder(),
              let urls = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else {
            customTemplates = []
            return
        }
        customTemplates = urls
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .map { url in
                NewFileTemplate(
                    id: "custom:\(url.path)",
                    title: url.deletingPathExtension().lastPathComponent,
                    fileName: L10n.tr("untitled.findertoolsview", "\(url.pathExtension)"),
                    symbol: "doc.badge.plus",
                    contents: nil,
                    customURL: url
                )
            }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private func persistCommonDirectories() {
        if let data = try? JSONEncoder().encode(commonDirectories) {
            UserDefaults.standard.set(data, forKey: directoriesKey)
        }
        onCommonDirectoriesChanged?()
    }

    nonisolated static func hashes(for url: URL) throws -> [(String, String)] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var md5 = Insecure.MD5()
        var sha1 = Insecure.SHA1()
        var sha256 = SHA256()
        var sha512 = SHA512()
        while true {
            let data = try handle.read(upToCount: 1_048_576) ?? Data()
            if data.isEmpty { break }
            md5.update(data: data)
            sha1.update(data: data)
            sha256.update(data: data)
            sha512.update(data: data)
        }
        func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
            digest.map { String(format: "%02x", $0) }.joined()
        }
        return [
            ("MD5", hex(md5.finalize())),
            ("SHA-1", hex(sha1.finalize())),
            ("SHA-256", hex(sha256.finalize())),
            ("SHA-512", hex(sha512.finalize()))
        ]
    }

    private func run(_ executable: String, arguments: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        do { try process.run() }
        catch { errorMessage = error.localizedDescription }
    }
}

struct FinderToolsView: View {
    @EnvironmentObject private var store: FinderToolsStore
    @EnvironmentObject private var context: FinderContextController
    @State private var showContextSettings = false
    @EnvironmentObject private var archives: ArchiveStore
    @EnvironmentObject private var diskScanner: DiskScanner
    @EnvironmentObject private var permissions: PermissionCenter
    @State private var showNewFilePicker = false
    @State private var showDiskScan = false

    private func extractSelection() {
        let items = store.items
        if items.isEmpty || items.contains(where: { $0.hasDirectoryPath }) {
            archives.chooseAndExtract()
        } else {
            archives.chooseDestination(for: items)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if store.items.isEmpty {
                ToolLauncher(heading: L10n.tr("file.actions"), hint: L10n.tr("copy.paths.calculate.hashes.convert.images.or.open")) {
                    ToolActionTile(title: L10n.tr("select.items"), symbol: "folder.badge.plus", detail: L10n.tr("open.file.or.folder")) { store.chooseItems() }
                    ToolActionTile(title: L10n.tr("new.file"), symbol: "doc.badge.plus", detail: L10n.tr("create.from.template")) { showNewFilePicker = true }
                } options: {
                    ToolOptionRow(title: L10n.tr("context.menu"), symbol: "cursorarrow.click.2") {
                        Text(context.enabled ? L10n.tr("enabled") : L10n.tr("off")).foregroundStyle(.secondary)
                        Button(L10n.tr("settings.dashboardpanel")) { showContextSettings = true }.accessibilityIdentifier("finder.contextSettings")
                    }
                    Divider().padding(.leading, 44)
                    ToolOptionRow(title: L10n.tr("folders.access"), symbol: "hand.raised") {
                        Button(L10n.tr("permissions")) {
                            NotificationCenter.default.post(name: .taioNavigate, object: AppSection.permissions)
                        }
                    }
                }
            } else {
                HSplitView {
                    List(store.items, id: \.self) { url in
                        HStack(spacing: 10) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 32, height: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(url.lastPathComponent)
                                Text(url.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                    .frame(minWidth: 300, idealWidth: 360)

                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            GroupBox(L10n.tr("file.actions")) {
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                                    FinderAction(L10n.tr("copy.path"), "doc.on.doc", store.copyPaths)
                                    FinderAction(L10n.tr("copy.name"), "textformat", store.copyFileNames)
                                    FinderAction(L10n.tr("copy.file.url"), "link", store.copyFileURLs)
                                    FinderAction(L10n.tr("copy.markdown.link"), "doc.badge.arrow.up", store.copyMarkdownLinks)
                                    FinderAction(L10n.tr("show.in.finder"), "finder", store.reveal)
                                    FinderAction(L10n.tr("open.in.terminal"), "terminal", store.openInTerminal)
                                    FinderAction(L10n.tr("open.with.another.app"), "arrow.up.forward.app", store.openWithApplication)
                                    FinderAction(L10n.tr("hide.show"), "eye.slash", store.toggleHidden)
                                    FinderAction(L10n.tr("copy.to.findertoolsview"), "plus.square.on.square", { store.copyOrMove(move: false) })
                                    FinderAction(L10n.tr("move.to.findertoolsview"), "folder", { store.copyOrMove(move: true) })
                                }
                                .padding(8)
                            }

                            GroupBox(L10n.tr("favorite.folders")) {
                                VStack(alignment: .leading, spacing: 10) {
                                    if store.commonDirectories.isEmpty {
                                        Text(L10n.tr("add.favorite.folders.to.copy.move.or.open"))
                                            .foregroundStyle(.secondary)
                                    } else {
                                        ForEach(store.commonDirectories) { directory in
                                            HStack {
                                                Label(directory.name, systemImage: "folder")
                                                Spacer()
                                                Menu {
                                                    Button(L10n.tr("open.in.finder")) { store.openCommonDirectory(directory) }
                                                    Button(L10n.tr("copy.here")) { store.copyOrMoveToCommonDirectory(directory, move: false) }
                                                    Button(L10n.tr("move.here")) { store.copyOrMoveToCommonDirectory(directory, move: true) }
                                                    Divider()
                                                    Button(L10n.tr("remove"), role: .destructive) { store.removeCommonDirectory(directory) }
                                                } label: { Image(systemName: "ellipsis.circle") }
                                            }
                                        }
                                    }
                                    Button(L10n.tr("add.favorite.folder.findertoolsview"), systemImage: "plus") { store.addCommonDirectory() }
                                }
                                .padding(8)
                            }

                            GroupBox(L10n.tr("file.hash")) {
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack {
                                        Button(L10n.tr("hash.first.file")) { store.calculateHashes() }
                                        if store.isWorking { ProgressView().controlSize(.small) }
                                    }
                                    ForEach(store.hashes, id: \.0) { name, value in
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(name).font(.caption).foregroundStyle(.secondary)
                                            Text(value).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                        }
                                    }
                                }
                                .padding(8)
                            }

                            GroupBox(L10n.tr("images.folders")) {
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 10)], spacing: 10) {
                                    FinderAction(L10n.tr("convert.to.png"), "photo", { store.convertFirstImage(to: .png) })
                                    FinderAction(L10n.tr("convert.to.jpeg"), "photo", { store.convertFirstImage(to: .jpeg) })
                                    FinderAction(L10n.tr("convert.to.heic"), "photo", { store.convertFirstImage(to: .heic) })
                                    FinderAction(L10n.tr("set.folder.icon"), "folder.badge.gearshape", store.setFolderIcon)
                                    FinderAction(L10n.tr("restore.folder.icon"), "arrow.uturn.backward", store.resetFolderIcon)
                                }
                                .padding(8)
                            }

                            GroupBox(L10n.tr("archives.disks")) {
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 10)], spacing: 10) {
                                    FinderAction(L10n.tr("compress.as.zip"), "archivebox", { archives.compress(items: store.items) })
                                    FinderAction(L10n.tr("extract.archive"), "arrow.down.doc", extractSelection)
                                    FinderAction(L10n.tr("scan.disk.space"), "chart.pie", {
                                        guard let item = store.items.first else { return }
                                        diskScanner.scan(item)
                                        showDiskScan = true
                                    })
                                }
                                .padding(8)
                            }
                        }
                        .padding(20)
                    }
                    .frame(minWidth: 380)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .navigationTitle(AppSection.finder.title)
        .sheet(isPresented: $showContextSettings) { FinderContextSettings(controller: context, access: context.access) }
        .toolbar {
            Button(L10n.tr("junk.files"), systemImage: "trash") { TAIOWindowLifecycle.shared.showMainWindow(section: .junk) }
            if !store.items.isEmpty {
                Button { store.chooseItems() } label: { Label(L10n.tr("choose"), systemImage: "folder.badge.plus") }
                Button { showNewFilePicker = true } label: { Label(L10n.tr("new.file"), systemImage: "doc.badge.plus") }
                Button(L10n.tr("context.menu.settings"), systemImage: "gearshape") { showContextSettings = true }
                    .accessibilityIdentifier("finder.contextSettings")
            }
        }
        .sheet(isPresented: $showNewFilePicker) {
            NewFileTemplatePicker(store: store)
                .frame(width: 540, height: 460)
        }
        .sheet(isPresented: $showDiskScan) {
            NavigationStack {
                DiskSpaceView()
                    .environmentObject(diskScanner)
            }
            .frame(width: 980, height: 680)
        }
        .alert(L10n.tr("action.failed"), isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button(L10n.tr("ok")) { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? L10n.tr("unknown.error")) }
    }
}

private struct NewFileTemplatePicker: View {
    @ObservedObject var store: FinderToolsStore
    @Environment(\.dismiss) private var dismiss
    @State private var selection: NewFileTemplate.ID?

    var body: some View {
        NavigationStack {
            List(store.allTemplates, selection: $selection) { template in
                HStack(spacing: 12) {
                    Image(systemName: template.symbol)
                        .frame(width: 24)
                        .foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(template.title)
                        Text(template.fileName).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if template.customURL != nil {
                        Button {
                            store.removeCustomTemplate(template)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.plain)
                        .help(L10n.tr("delete.custom.template"))
                    }
                }
                .contentShape(Rectangle())
                .tag(template.id)
                .onTapGesture(count: 2) {
                    store.createFile(from: template)
                    if store.errorMessage == nil { dismiss() }
                }
            }
            .navigationTitle(L10n.tr("choose.template"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.tr("cancel")) { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button(L10n.tr("import.template.findertoolsview"), systemImage: "square.and.arrow.down") { store.importCustomTemplate() }
                    Button(L10n.tr("create")) {
                        guard let selection, let template = store.allTemplates.first(where: { $0.id == selection }) else { return }
                        store.createFile(from: template)
                        if store.errorMessage == nil { dismiss() }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selection == nil)
                }
            }
        }
    }
}

private struct FinderAction: View {
    let title: String
    let symbol: String
    let action: () -> Void

    init(_ title: String, _ symbol: String, _ action: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.action = action
    }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5)
        }
        .buttonStyle(.bordered)
    }
}
