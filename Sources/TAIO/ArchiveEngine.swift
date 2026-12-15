import Foundation

/// Finder and the main window share the same limit. Waiting jobs don't spin
/// or occupy worker threads, and cancelled jobs never launch a subprocess.
actor ArchiveGate {
    static let shared = ArchiveGate()
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func run<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        if active >= 2 { await withCheckedContinuation { waiters.append($0) } }
        else { active += 1 }
        defer {
            if waiters.isEmpty { active -= 1 }
            else { waiters.removeFirst().resume() }
        }
        try Task.checkCancellation()
        return try await work()
    }
}

enum ArchiveEngine {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func executable(_ names: [String]) -> String? {
        for name in names {
            for directory in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"] {
                let path = "\(directory)/\(name)"
                if FileManager.default.isExecutableFile(atPath: path) { return path }
            }
        }
        return nil
    }

    static func run(_ tool: String, arguments: [String], directory: URL? = nil, output: URL? = nil, password: String = "") async throws {
        guard password.utf8.count <= 1024, !password.utf8.contains(0), !password.contains("\n"), !password.contains("\r") else {
            throw Failure(message: L10n.tr("the.archive.tool.cannot.handle.this.password.length"))
        }
        // A bare -p on creation prompts twice. Extraction requests one line.
        let input = password.isEmpty ? nil : Data(String(repeating: password + "\n", count: arguments.first == "a" ? 2 : 1).utf8)
        // Never let bsdtar enter a terminal prompt on an encrypted file with
        // an unexpected extension. It retries forever when stdin is /dev/null.
        var args = arguments
        if tool == "/usr/bin/bsdtar", let operation = args.first, ["-tf", "-tvf", "-xkf"].contains(operation) {
            args += ["--passphrase", UUID().uuidString]
        }
        let (status, message) = try await ProcessOutputDrain.run(tool, arguments: args, directory: directory, output: output, input: input)
        guard status == 0 else {
            if !password.isEmpty { throw Failure(message: L10n.tr("encrypted.archive.failed.check.the.password.file.integrity")) }
            if message.localizedCaseInsensitiveContains("encrypt") || message.localizedCaseInsensitiveContains("passphrase") ||
                (args.first == "l" && status == 255) {
                throw Failure(message: L10n.tr("this.archive.may.be.encrypted.enter.the.password"))
            }
            throw Failure(message: message.isEmpty ? L10n.tr("archive.tool.error", "\(status)") : message)
        }
    }

    static func validEntry(_ name: String) -> Bool {
        let normalized = name.replacingOccurrences(of: "\\", with: "/")
        return !normalized.isEmpty && !normalized.hasPrefix("/") &&
            !normalized.split(separator: "/").contains("..") &&
            !normalized.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    }

    private static func inspect(_ archive: URL, work: URL) async throws {
        let names = work.appending(path: "names-" + UUID().uuidString)
        let details = work.appending(path: "types-" + UUID().uuidString)
        try await run("/usr/bin/bsdtar", arguments: ["-tf", archive.path], output: names)
        try await run("/usr/bin/bsdtar", arguments: ["-tvf", archive.path], output: details)
        for file in [names, details] {
            guard let size = FileSnapshot(file)?.bytes, size <= 32 * 1024 * 1024 else {
                throw Failure(message: L10n.tr("archive.listing.too.large.process.in.batches"))
            }
        }
        let paths = try String(contentsOf: names, encoding: .utf8).split(separator: "\n")
        let lines = try String(contentsOf: details, encoding: .utf8).split(separator: "\n")
        guard !paths.isEmpty, paths.count == lines.count else { throw Failure(message: L10n.tr("archive.listing.empty.or.incomplete")) }
        for (path, line) in zip(paths, lines) {
            try Task.checkCancellation()
            guard validEntry(String(path)), line.first == "-" || line.first == "d" || line.first == "l" else {
                throw Failure(message: L10n.tr("extraction.blocked.due.to.unsafe.paths.hard.links"))
            }
        }
    }

    static func destination(for source: URL, in parent: URL) -> URL {
        let name = source.lastPathComponent
        let suffixes = [".7z.001", ".tar.gz", ".tar.xz", ".tar.zst", ".tar.bz2"]
        let base = suffixes.first(where: { name.lowercased().hasSuffix($0) }).map { String(name.dropLast($0.count)) }
            ?? source.deletingPathExtension().lastPathComponent
        let safe = base.isEmpty || base == "." || base == ".." ? L10n.tr("extracted.files") : base
        var candidate = parent.appending(path: safe)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = parent.appending(path: "\(safe) \(number)")
            number += 1
        }
        return candidate
    }

    @discardableResult
    static func extract(_ source: URL, to destination: URL, password: String = "", intoFolder: Bool = false) async throws -> URL {
        try await ArchiveGate.shared.run {
            try await FinderFileOperations.prepareCloudRead(source)
            guard let original = FileSnapshot(source), !original.directory else { throw CocoaError(.fileReadNoSuchFile) }
            let name = source.lastPathComponent.lowercased()
            if source.deletingPathExtension().pathExtension.lowercased() == "7z",
               Int(source.pathExtension) != nil, !name.hasSuffix(".7z.001") {
                throw Failure(message: L10n.tr("keep.all.parts.together.and.select.only.7z"))
            }
            let archive = [".zip", ".tar", ".tar.gz", ".tgz", ".tar.xz", ".tar.zst", ".tar.bz2", ".tbz2", ".txz"]
                .contains { name.hasSuffix($0) }
            let compressed = ["xz", "zst", "zstd", "gz", "bz2"].contains(source.pathExtension.lowercased())
            let output = intoFolder ? self.destination(for: source, in: destination) : destination
            return try await stage(output, publishIn: intoFolder ? destination : nil) { work, result in
                if !archive && compressed {
                    let tools: [String] = switch source.pathExtension.lowercased() {
                    case "xz": ["xz"]
                    case "gz": ["gzip"]
                    case "bz2": ["bzip2"]
                    default: ["zstd"]
                    }
                    guard let tool = executable(tools) else { throw Failure(message: L10n.tr("is.not.installed", "\(tools[0])")) }
                    try await run(tool, arguments: ["-dc", "--", source.path], output: result)
                } else {
                    try FileManager.default.createDirectory(at: result, withIntermediateDirectories: false)
                    let isEncryptedZIP = try await BackgroundWork.run {
                        name.hasSuffix(".zip") ? try PasswordZIP.encrypted(source) : false
                    }
                    if isEncryptedZIP {
                        try await BackgroundWork.run { try PasswordZIP.extract(source, to: result, password: password) }
                    } else if name.hasSuffix(".7z.001") ||
                                ((name.hasSuffix(".7z") || name.hasSuffix(".rar")) && !password.isEmpty) {
                        try await SevenZip.extract(source, to: result, work: work, password: password)
                    } else {
                        try await inspect(source, work: work)
                        guard original == FileSnapshot(source) else { throw Failure(message: L10n.tr("archive.changed.select.it.again")) }
                        try await run("/usr/bin/bsdtar", arguments: ["-xkf", source.path, "--no-same-owner", "--no-same-permissions", "-C", result.path])
                    }
                    try checkExtractedFiles(result)
                }
                guard original == FileSnapshot(source) else { throw Failure(message: L10n.tr("archive.changed.select.it.again")) }
            }
        }
    }

    // Only allow a relative link whose complete chain resolves within this
    // private extraction tree. Never follow a component before validating it.
    private static func validateLink(_ file: URL, in root: URL) throws {
        let invalid = Failure(message: L10n.tr("external.broken.or.circular.link.detected.destination.unchanged"))
        guard file.path.hasPrefix(root.path + "/") else { throw invalid }
        var parent = file.deletingLastPathComponent()
        var pending = [file.lastPathComponent]
        var hops = 0
        while let name = pending.popLast() {
            try Task.checkCancellation()
            if name == "." { continue }
            if name == ".." {
                guard parent.path.hasPrefix(root.path + "/") else { throw invalid }
                parent.deleteLastPathComponent()
                continue
            }
            let child = parent.appending(path: name, directoryHint: .notDirectory)
            var entry = stat()
            guard lstat(child.path, &entry) == 0 else { throw invalid }
            switch entry.st_mode & S_IFMT {
            case S_IFLNK:
                hops += 1
                guard hops <= 40 else { throw invalid }
                let target = try FileManager.default.destinationOfSymbolicLink(atPath: child.path)
                guard !target.isEmpty, !target.hasPrefix("/") else { throw invalid }
                pending.append(contentsOf: target.split(separator: "/").reversed().map(String.init))
            case S_IFDIR: parent = child
            case S_IFREG:
                guard pending.isEmpty, entry.st_nlink == 1 else { throw invalid }
                return
            default: throw invalid
            }
        }
        // A directory link back to its own parent (or an ancestor) is cyclic.
        guard parent.path != root.path, !file.path.hasPrefix(parent.path + "/") else { throw invalid }
    }

    private static func checkExtractedFiles(_ result: URL) throws {
        // Foundation may shorten /private/var to /var, while an enumerator
        // returns /private/var. Compare only paths with the same physical root.
        guard let physical = realpath(result.path, nil) else { throw CocoaError(.fileReadUnknown) }
        defer { free(physical) }
        let root = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
        var unreadable = false
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, errorHandler: { _, _ in
            unreadable = true; return false
        }) else { throw CocoaError(.fileReadUnknown) }
        for case let file as URL in files {
            try Task.checkCancellation()
            if let item = FileSnapshot(file) {
                guard item.directory || item.singleFile else { throw Failure(message: L10n.tr("hard.link.detected.destination.unchanged")) }
            } else if (try? file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                try validateLink(file, in: root)
            } else {
                throw Failure(message: L10n.tr("links.or.special.files.detected.destination.unchanged"))
            }
        }
        guard !unreadable else { throw CocoaError(.fileReadNoPermission) }
    }

    private static func publish(_ result: URL, to target: URL, in folder: URL?) throws -> URL {
        let fm = FileManager.default
        guard let folder, FileSnapshot(result)?.directory == true else {
            try fm.moveItem(at: result, to: target)
            return target
        }
        let contents = try fm.contentsOfDirectory(at: result, includingPropertiesForKeys: nil)
        // Keep the original directory layout when names are free. On any
        // collision publish the entire tree in a separate numbered folder.
        if contents.contains(where: { fm.fileExists(atPath: folder.appending(path: $0.lastPathComponent).path) }) {
            try fm.moveItem(at: result, to: target)
            return target
        }
        for file in contents { try fm.moveItem(at: file, to: folder.appending(path: file.lastPathComponent)) }
        return contents.count == 1 ? folder.appending(path: contents[0].lastPathComponent) : folder
    }

    @discardableResult
    static func stage(_ destination: URL, publishIn folder: URL? = nil, work: (URL, URL) async throws -> Void) async throws -> URL {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path) else { throw CocoaError(.fileWriteFileExists) }
        let temp = destination.deletingLastPathComponent().appending(path: ".TAIO-Archive-\(UUID())")
        try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        let result = temp.appending(path: destination.lastPathComponent)
        try await work(temp, result)
        try Task.checkCancellation()
        return try publish(result, to: destination, in: folder)
    }
}
