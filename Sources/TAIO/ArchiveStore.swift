import AppKit
import Foundation

enum ArchiveFormat: String, CaseIterable, Identifiable, Sendable {
    var supportsMultiple: Bool { self == .zip || self == .tarGzip || self == .sevenZip }
    case zip, sevenZip, rar, tarGzip, xz, zstd, dmg
    var id: String { rawValue }
    var title: String {
        switch self {
        case .zip: "ZIP"
        case .sevenZip: "7Z"
        case .rar: "RAR"
        case .tarGzip: "TAR.GZ"
        case .xz: "XZ"
        case .zstd: "ZSTD"
        case .dmg: "DMG"
        }
    }
    var fileExtension: String {
        switch self {
        case .zip: "zip"
        case .sevenZip: "7z"
        case .rar: "rar"
        case .tarGzip: "tar.gz"
        case .xz: "xz"
        case .zstd: "zst"
        case .dmg: "dmg"
        }
    }
}

enum ArchiveJobState: Equatable {
    case running, succeeded, failed(String), cancelled
}

struct ArchiveJob: Identifiable {
    let id: UUID
    let title: String
    let source: URL
    var destination: URL
    var state: ArchiveJobState
    let startedAt: Date
    var fileAccessDenied = false
}

@MainActor
final class ArchiveStore: ObservableObject {
    @Published private(set) var jobs: [ArchiveJob] = []
    @Published var format: ArchiveFormat = .zip
    @Published var keepParentFolder = true
    @Published var password = ""
    @Published var splitVolumeMB = 0
    @Published var compressionLevel = 1
    @Published var solidCompression = true
    private var archiveTasks: [UUID: Task<Void, Never>] = [:]

    var external7Z: Bool { SevenZip.tool != nil }

    func chooseAndCompress() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = format != .xz && format != .zstd
        panel.allowsMultipleSelection = format.supportsMultiple
        panel.prompt = L10n.tr("choose")
        guard panel.runModal() == .OK else { return }
        chooseCompression(for: panel.urls, as: format)
    }

    func chooseCompression(for sources: [URL], as selected: ArchiveFormat) {
        guard let source = sources.first else { return }
        let save = NSSavePanel()
        save.nameFieldStringValue = (sources.count > 1 ? L10n.tr("taio.archive") : source.deletingPathExtension().lastPathComponent) + "." + selected.fileExtension
        save.prompt = L10n.tr("compress.as") + selected.title
        guard save.runModal() == .OK, let destination = save.url else { return }
        if sources.count == 1 {
            compress(source: source, destination: destination, format: selected, keepParentFolder: keepParentFolder)
        } else {
            compress(items: sources, destination: destination, format: selected)
        }
    }

    func chooseAndExtract() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = L10n.tr("extract")
        guard panel.runModal() == .OK else { return }
        chooseDestination(for: panel.urls)
    }

    func chooseDestination(for sources: [URL]) {
        guard !sources.isEmpty else { return }
        if sources.count == 1, let source = sources.first, source.pathExtension.lowercased() == "dmg" {
            extract(source: source, destination: source.deletingLastPathComponent())
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = sources.count == 1 ? L10n.tr("extract.here") : L10n.tr("extract.into.separate.folders")
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let batchPassword = password
        password = ""
        for source in sources {
            if sources.count > 1, source.pathExtension.lowercased() == "dmg" {
                addFailure(title: L10n.tr("skip.disk.images"), source: source, destination: destination, message: L10n.tr("open.disk.images.separately.to.mount.them"))
            } else {
                extract(source: source, destination: destination, separate: sources.count > 1, batchPassword: batchPassword)
            }
        }
    }

    private var level: Int { [1, 6, 9][min(2, max(0, compressionLevel))] }

    func compress(source: URL, destination: URL, format: ArchiveFormat, keepParentFolder: Bool = true) {
        guard !FileManager.default.fileExists(atPath: destination.path),
              !FinderFileOperations.isInside(destination, directory: source) else {
            addFailure(title: L10n.tr("compress"), source: source, destination: destination, message: L10n.tr("use.a.new.name.and.save.outside.the"))
            return
        }
        if !password.isEmpty, format == .zip {
            submitEncryptedZIP([source], to: destination, keepParent: keepParentFolder)
            return
        }
        guard password.isEmpty || format == .sevenZip || format == .rar else {
            addFailure(title: L10n.tr("compress"), source: source, destination: destination, message: L10n.tr("this.format.cannot.encrypt.choose.zip.or.clear"))
            return
        }
        if (format == .sevenZip || format == .rar) && !(0...102400).contains(splitVolumeMB) {
            addFailure(title: L10n.tr("compress"), source: source, destination: destination, message: L10n.tr("part.size.must.be.0.102400.mb.use"))
            return
        }
        let secret = password
        defer { password = "" }
        let command: (String, [String], URL?)
        let directory = !keepParentFolder && FileSnapshot(source)?.directory == true
        let cwd = directory ? source : source.deletingLastPathComponent()
        let relative = directory ? "." : source.lastPathComponent
        var stageOutput = true
        switch format {
        case .zip:
            var arguments = ["-c", "-k", "--sequesterRsrc", "--zlibCompressionLevel", String(level)]
            if keepParentFolder { arguments.append("--keepParent") }
            arguments.append(contentsOf: [source.path, destination.path])
            command = ("/usr/bin/ditto", arguments, nil)
        case .sevenZip:
            if !password.isEmpty || splitVolumeMB > 0 || external7Z {
                submitSevenZip([source], to: destination, keepParent: keepParentFolder)
                return
            }
            command = ("/usr/bin/bsdtar", ["-cf", destination.path, "--format=7zip", "--options",
                "7zip:compression-level=\(level)", "--", relative], cwd)
        case .rar:
            stageOutput = splitVolumeMB == 0
            guard let tool = Self.findExecutable(["rar"]) else {
                addFailure(title: L10n.tr("compress.archivestore", "\(source.lastPathComponent)"), source: source, destination: destination, message: L10n.tr("creating.rar.requires.rarlab.s.rar.command.taio"))
                return
            }
            var arguments = ["a", "-idq", "-ep1"]
            arguments.append(contentsOf: ["-m\(max(0, min(5, compressionLevel + 3)))"])
            if !password.isEmpty { arguments.append("-p") }
            if splitVolumeMB > 0 { arguments.append("-v\(splitVolumeMB)m") }
            arguments.append(contentsOf: [destination.path, source.path])
            command = (tool, arguments, nil)
        case .tarGzip:
            command = ("/usr/bin/bsdtar", ["-czf", destination.path, "--options", "gzip:compression-level=\(level)", "--", relative], cwd)
        case .xz, .zstd:
            guard let tool = Self.findExecutable([format == .xz ? "xz" : "zstd"]), FileSnapshot(source)?.directory == false else {
                addFailure(title: L10n.tr("compress"), source: source, destination: destination, message: L10n.tr("install.the.required.tool.and.select.a.single"))
                return
            }
            let level = "-\(compressionLevel + 3)"
            submit(title: L10n.tr("compress.archivestore", "\(source.lastPathComponent)"), source: source, destination: destination) {
                try await ArchiveGate.shared.run {
                    try await ArchiveEngine.stage(destination) { _, result in
                        try await ArchiveEngine.run(tool, arguments: ["-c", level, "--", source.path], output: result)
                    }
                }
            }
            return
        case .dmg:
            command = ("/usr/bin/hdiutil", ["create", "-format", "UDZO", "-srcfolder", source.path, destination.path], nil)
        }
        let title = L10n.tr("compress.archivestore", "\(source.lastPathComponent)")
        if !stageOutput {
            start(title: title, source: source, destination: destination, command: command, password: secret)
        } else {
            submit(title: title, source: source, destination: destination) {
                try await ArchiveGate.shared.run {
                    try await ArchiveEngine.stage(destination) { _, result in
                        let arguments = command.1.map { $0 == destination.path ? result.path : $0 }
                        try await ArchiveEngine.run(command.0, arguments: arguments, directory: command.2, password: secret)
                    }
                }
            }
        }
    }

    private func submitSevenZip(_ items: [URL], to destination: URL, keepParent: Bool) {
        guard let first = items.first else { return }
        let secret = password, volume = splitVolumeMB, solid = solidCompression
        let compression = Self.sevenZipLevel(compressionLevel)
        password = ""
        submit(title: (secret.isEmpty ? "7Z" : L10n.tr("encrypted.7z")) + L10n.tr("items", "\(items.count)"), source: first, destination: destination) {
            try await SevenZip.create(items: items, to: destination, keepParent: keepParent,
                                      password: secret, volumeMB: volume, level: compression, solid: solid)
        }
    }

    private func submitEncryptedZIP(_ items: [URL], to destination: URL, keepParent: Bool) {
        guard let first = items.first else { return }
        let secret = password, compression = level
        password = ""
        submit(title: L10n.tr("encrypted.zip.items", "\(items.count)"), source: first, destination: destination) {
            try await PasswordZIP.create(items: items, to: destination, password: secret,
                                         level: compression, keepParent: keepParent)
        }
    }

    func compress(items: [URL]) {
        guard !items.isEmpty else { return }
        let save = NSSavePanel()
        save.nameFieldStringValue = (items.count == 1 ? items[0].deletingPathExtension().lastPathComponent : L10n.tr("taio.archive")) + ".zip"
        save.allowedContentTypes = [.zip]
        save.prompt = L10n.tr("compress.as.zip")
        guard save.runModal() == .OK, let destination = save.url else { return }
        compress(items: items, destination: destination)
    }

    func compress(items: [URL], destination: URL, format: ArchiveFormat = .zip) {
        guard !items.isEmpty else { return }
        if format == .sevenZip && (!password.isEmpty || splitVolumeMB > 0 || external7Z) {
            submitSevenZip(items, to: destination, keepParent: true)
            return
        }
        if !password.isEmpty && format == .zip {
            submitEncryptedZIP(items, to: destination, keepParent: true)
            return
        }
        guard password.isEmpty, format.supportsMultiple, format != .sevenZip || splitVolumeMB == 0 else {
            addFailure(title: L10n.tr("compress"), source: items[0], destination: destination, message: L10n.tr("multi.file.encryption.supports.zip.and.7z.unencrypted"))
            return
        }
        let level = self.level
        submit(title: L10n.tr("archive.compress.multiple", "\(items.count)", "\(format.title)"), source: items[0], destination: destination) {
            try await FinderArchive.create(items: items, destination: destination, format: format, level: level)
        }
    }

    func extract(source: URL, destination: URL, separate: Bool = false, batchPassword: String? = nil) {
        if source.pathExtension.lowercased() == "dmg" {
            start(title: L10n.tr("mount", "\(source.lastPathComponent)"), source: source, destination: source,
                  command: ("/usr/bin/hdiutil", ["attach", source.path], nil))
            return
        }
        let password = batchPassword ?? self.password
        self.password = ""
        let output = separate ? nextDirectory(source, parent: destination) : destination
        submit(title: L10n.tr("extract.archivestore", "\(source.lastPathComponent)"), source: source, destination: output) {
            if separate { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false) }
            do {
                return try await ArchiveEngine.extract(source, to: output, password: password, intoFolder: true)
            } catch {
                if separate { _ = rmdir(output.path) }
                throw error
            }
        }
    }

    private func nextDirectory(_ source: URL, parent: URL) -> URL {
        let root = ArchiveEngine.destination(for: source, in: parent)
        var candidate = root
        var n = 2
        while jobs.contains(where: { $0.state == .running && $0.destination.standardizedFileURL == candidate.standardizedFileURL }) ||
                FileManager.default.fileExists(atPath: candidate.path) {
            candidate = parent.appending(path: "\(root.lastPathComponent) \(n)")
            n += 1
        }
        return candidate
    }

    func clearFinished() { jobs.removeAll { $0.state != .running } }

    func cancel(_ job: ArchiveJob) {
        archiveTasks[job.id]?.cancel()
        update(job.id, state: .cancelled)
    }

    func reveal(_ job: ArchiveJob) { NSWorkspace.shared.activateFileViewerSelecting([job.destination]) }

    private func start(title: String, source: URL, destination: URL, command: (String, [String], URL?), password: String = "") {
        submit(title: title, source: source, destination: destination) {
            try await ArchiveGate.shared.run {
                try await ArchiveEngine.run(command.0, arguments: command.1, directory: command.2, password: password)
                return destination
            }
        }
    }

    private func submit(title: String, source: URL, destination: URL, work: @Sendable @escaping () async throws -> URL) {
        let id = UUID()
        jobs.insert(ArchiveJob(id: id, title: title, source: source, destination: destination, state: .running, startedAt: Date()), at: 0)
        archiveTasks[id] = Task {
            defer { archiveTasks[id] = nil }
            do {
                try Task.checkCancellation()
                let result = try await work()
                if let index = jobs.firstIndex(where: { $0.id == id && $0.state == .running }) {
                    jobs[index].destination = result
                }
                update(id, state: .succeeded)
            } catch is CancellationError { update(id, state: .cancelled) }
            catch {
                if PermissionID.isAccessDenied(error), let index = jobs.firstIndex(where: { $0.id == id }) {
                    jobs[index].fileAccessDenied = true
                }
                update(id, state: .failed(error.localizedDescription))
            }
        }
    }

    private func addFailure(title: String, source: URL, destination: URL, message: String) {
        jobs.insert(ArchiveJob(id: UUID(), title: title, source: source, destination: destination, state: .failed(message), startedAt: Date()), at: 0)
    }

    private static func findExecutable(_ names: [String]) -> String? {
        ArchiveEngine.executable(names)
    }

    static func available(_ format: ArchiveFormat) -> Bool {
        switch format {
        case .sevenZip: FileManager.default.isExecutableFile(atPath: "/usr/bin/bsdtar") || findExecutable(["7zz", "7z"]) != nil
        case .rar: findExecutable(["rar"]) != nil
        case .xz: findExecutable(["xz"]) != nil
        case .zstd: findExecutable(["zstd"]) != nil
        default: true
        }
    }

    private static func sevenZipLevel(_ level: Int) -> Int {
        switch level {
        case 0: 1
        case 2: 9
        default: 5
        }
    }

    private func update(_ id: UUID, state: ArchiveJobState) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), jobs[index].state == .running else { return }
        jobs[index].state = state
    }
}
