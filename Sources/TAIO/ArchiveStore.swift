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
        panel.prompt = "选择"
        guard panel.runModal() == .OK else { return }
        chooseCompression(for: panel.urls, as: format)
    }

    func chooseCompression(for sources: [URL], as selected: ArchiveFormat) {
        guard let source = sources.first else { return }
        let save = NSSavePanel()
        save.nameFieldStringValue = (sources.count > 1 ? "TAIO 归档" : source.deletingPathExtension().lastPathComponent) + "." + selected.fileExtension
        save.prompt = "压缩为 " + selected.title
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
        panel.prompt = "解压"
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
        panel.prompt = sources.count == 1 ? "解压到这里" : "逐个解压到独立目录"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let batchPassword = password
        password = ""
        for source in sources {
            if sources.count > 1, source.pathExtension.lowercased() == "dmg" {
                addFailure(title: "跳过磁盘映像", source: source, destination: destination, message: "请单独打开磁盘映像以挂载。")
            } else {
                extract(source: source, destination: destination, separate: sources.count > 1, batchPassword: batchPassword)
            }
        }
    }

    private var level: Int { [1, 6, 9][min(2, max(0, compressionLevel))] }

    func compress(source: URL, destination: URL, format: ArchiveFormat, keepParentFolder: Bool = true) {
        guard !FileManager.default.fileExists(atPath: destination.path),
              !FinderFileOperations.isInside(destination, directory: source) else {
            addFailure(title: "压缩", source: source, destination: destination, message: "请使用新名称，且不要把归档放入源文件夹。")
            return
        }
        if !password.isEmpty, format == .zip {
            submitEncryptedZIP([source], to: destination, keepParent: keepParentFolder)
            return
        }
        guard password.isEmpty || format == .sevenZip || format == .rar else {
            addFailure(title: "压缩", source: source, destination: destination, message: "当前格式不支持密码加密，请改用 ZIP 或清空密码。")
            return
        }
        if (format == .sevenZip || format == .rar) && !(0...102400).contains(splitVolumeMB) {
            addFailure(title: "压缩", source: source, destination: destination, message: "分卷大小应为 0 至 102400 MB，0 表示不分卷。")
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
                addFailure(title: "压缩 \(source.lastPathComponent)", source: source, destination: destination, message: "创建 RAR 需要 RARLAB 的 rar 命令行工具；TAIO 不会内置专有 RAR 创建器。")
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
                addFailure(title: "压缩", source: source, destination: destination, message: "请确认已安装对应工具，并选择单个文件。")
                return
            }
            let level = "-\(compressionLevel + 3)"
            submit(title: "压缩 \(source.lastPathComponent)", source: source, destination: destination) {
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
        let title = "压缩 \(source.lastPathComponent)"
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
        submit(title: (secret.isEmpty ? "7Z" : "加密 7Z") + " · \(items.count) 个项目", source: first, destination: destination) {
            try await SevenZip.create(items: items, to: destination, keepParent: keepParent,
                                      password: secret, volumeMB: volume, level: compression, solid: solid)
        }
    }

    private func submitEncryptedZIP(_ items: [URL], to destination: URL, keepParent: Bool) {
        guard let first = items.first else { return }
        let secret = password, compression = level
        password = ""
        submit(title: "加密 ZIP · \(items.count) 个项目", source: first, destination: destination) {
            try await PasswordZIP.create(items: items, to: destination, password: secret,
                                         level: compression, keepParent: keepParent)
        }
    }

    func compress(items: [URL]) {
        guard !items.isEmpty else { return }
        let save = NSSavePanel()
        save.nameFieldStringValue = (items.count == 1 ? items[0].deletingPathExtension().lastPathComponent : "TAIO 归档") + ".zip"
        save.allowedContentTypes = [.zip]
        save.prompt = "压缩为 ZIP"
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
            addFailure(title: "压缩", source: items[0], destination: destination, message: "多项加密支持 ZIP 和 7Z。普通多项压缩还支持 TAR.GZ。")
            return
        }
        let level = self.level
        submit(title: "压缩 \(items.count) 个项目 · \(format.title)", source: items[0], destination: destination) {
            try await FinderArchive.create(items: items, destination: destination, format: format, level: level)
        }
    }

    func extract(source: URL, destination: URL, separate: Bool = false, batchPassword: String? = nil) {
        if source.pathExtension.lowercased() == "dmg" {
            start(title: "挂载 \(source.lastPathComponent)", source: source, destination: source,
                  command: ("/usr/bin/hdiutil", ["attach", source.path], nil))
            return
        }
        let password = batchPassword ?? self.password
        self.password = ""
        let output = separate ? nextDirectory(source, parent: destination) : destination
        submit(title: "解压 \(source.lastPathComponent)", source: source, destination: output) {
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
            catch { update(id, state: .failed(error.localizedDescription)) }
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
