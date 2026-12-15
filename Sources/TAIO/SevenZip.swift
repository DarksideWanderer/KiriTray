import Foundation

enum SevenZip {
    static let missing = ArchiveEngine.Failure(message: L10n.tr("requires.7.zip.install.7zz.or.run.brew"))
    static var tool: String? { ArchiveEngine.executable(["7zz", "7z"]) }

    static func create(items: [URL], to destination: URL, keepParent: Bool,
                       password: String, volumeMB: Int, level: Int, solid: Bool) async throws -> URL {
        try await ArchiveGate.shared.run {
            guard let tool else { throw missing }
            guard let first = items.first, (0...102400).contains(volumeMB),
                  Set(items.map { $0.lastPathComponent.lowercased() }).count == items.count else {
                throw ArchiveEngine.Failure(message: L10n.tr("check.part.size.and.duplicate.names"))
            }
            let fm = FileManager.default
            let split = volumeMB > 0
            // Publish the whole set in a single rename. Never let the external
            // tool update existing volumes or expose an unfinished first part.
            let target = split ? destination.appendingPathExtension("parts") : destination
            guard !fm.fileExists(atPath: destination.path),
                  !items.contains(where: { FinderFileOperations.isInside(target, directory: $0) }) else {
                throw ArchiveEngine.Failure(message: L10n.tr("use.a.new.name.outside.the.source.folder"))
            }
            for item in items { try await FinderFileOperations.prepareCloudRead(item) }
            let published = try await ArchiveEngine.stage(target) { work, result in
                let cwd: URL
                let inputs: [String]
                if items.count == 1 && !keepParent && FileSnapshot(first)?.directory == true {
                    cwd = first
                    inputs = ["."]
                } else {
                    let parent = first.deletingLastPathComponent()
                    if items.allSatisfy({ $0.deletingLastPathComponent().standardizedFileURL == parent.standardizedFileURL }) {
                        cwd = parent
                    } else {
                        cwd = work.appending(path: UUID().uuidString)
                        try fm.createDirectory(at: cwd, withIntermediateDirectories: false)
                        for item in items {
                            try Task.checkCancellation()
                            _ = try FinderFileOperations.transfer(source: item, to: cwd, move: false)
                        }
                    }
                    inputs = items.map(\.lastPathComponent)
                }
                if split { try fm.createDirectory(at: result, withIntermediateDirectories: false) }
                let archive = split ? result.appending(path: destination.lastPathComponent) : result
                var args = ["a", "-t7z", "-y", "-sccUTF-8", "-spd", "-mmt=2", "-mx=\(level)", "-ms=\(solid ? "on" : "off")"]
                if !password.isEmpty { args += ["-p", "-mhe=on"] }
                if split { args.append("-v\(volumeMB)m") }
                args += [archive.path, "--"] + inputs
                try await ArchiveEngine.run(tool, arguments: args, directory: cwd, password: password)
                let firstPart = split ? archive.appendingPathExtension("001") : archive
                guard FileSnapshot(firstPart)?.singleFile == true else {
                    throw ArchiveEngine.Failure(message: L10n.tr("incomplete.7z.archive"))
                }
                if !password.isEmpty {
                    // Fail closed if the installed engine ignored the password
                    // or cannot read the protected header with the same input.
                    let listing = work.appending(path: UUID().uuidString)
                    try await list(firstPart, into: listing, password: password, tool: tool)
                    let entries = try String(contentsOf: listing, encoding: .utf8)
                    guard entries.contains("Encrypted = +"), entries.contains("7zAES") else {
                        throw ArchiveEngine.Failure(message: L10n.tr("7z.encryption.unverified.archive.not.saved"))
                    }
                }
            }
            return split ? published.appending(path: destination.lastPathComponent + ".001") : published
        }
    }

    private static func list(_ source: URL, into output: URL, password: String, tool: String) async throws {
        try await ArchiveEngine.run(tool, arguments: ["l", "-ba", "-slt", "-sccUTF-8", "--", source.path],
                                    output: output, password: password)
        guard let size = FileSnapshot(output)?.bytes, size <= 32 * 1024 * 1024 else {
            throw ArchiveEngine.Failure(message: L10n.tr("listing.too.large.process.in.batches"))
        }
    }

    static func extract(_ source: URL, to output: URL, work: URL, password: String) async throws {
        guard let tool else { throw missing }
        let listing = work.appending(path: UUID().uuidString)
        try await list(source, into: listing, password: password, tool: tool)
        let lines = try String(contentsOf: listing, encoding: .utf8).split(separator: "\n")
        var paths = Set<String>()
        for line in lines {
            try Task.checkCancellation()
            if line.hasPrefix("Path = ") {
                let path = String(line.dropFirst(7))
                guard ArchiveEngine.validEntry(path), paths.insert(path).inserted else {
                    throw ArchiveEngine.Failure(message: L10n.tr("duplicate.or.invalid.paths.extraction.blocked"))
                }
            }
            if line.hasPrefix("Symbolic Link = ") || line.hasPrefix("Hard Link = ") ||
                (line.hasPrefix("Attributes = ") && line.contains(" l")) {
                throw ArchiveEngine.Failure(message: L10n.tr("archive.contains.links.review.contents.first"))
            }
        }
        guard !paths.isEmpty else { throw ArchiveEngine.Failure(message: L10n.tr("no.valid.archive.listing")) }
        try await ArchiveEngine.run(tool, arguments: ["x", "-sccUTF-8", "-aos", "-mmt=2", "-o\(output.path)", "--", source.path],
                                    password: password)
    }
}
