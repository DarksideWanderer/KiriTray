import Foundation

/// Stage coordinated reads, then publish a complete archive without replacing existing data.
enum FinderArchive {
    static func create(items: [URL], destination: URL, tarGzip: Bool = false) async throws -> URL {
        try await create(items: items, destination: destination, format: tarGzip ? .tarGzip : .zip, level: 6)
    }

    static func create(items: [URL], destination: URL, format: ArchiveFormat, level: Int) async throws -> URL {
        try await ArchiveGate.shared.run {
            try await createStaged(items: items, destination: destination, format: format, level: level)
        }
    }

    private static func createStaged(items: [URL], destination: URL, format: ArchiveFormat, level: Int) async throws -> URL {
        guard !items.isEmpty else { throw CocoaError(.fileReadNoSuchFile) }
        guard Set(items.map { $0.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased() }).count == items.count else {
            throw NSError(domain: "TAIO.Archive", code: 1, userInfo: [NSLocalizedDescriptionKey: L10n.tr("duplicate.names.compress.separately.to.avoid.overwriting.files")])
        }
        for item in items where FinderFileOperations.isInside(destination, directory: item) {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path) else { throw CocoaError(.fileWriteFileExists) }
        let work = fm.temporaryDirectory.appendingPathComponent("TAIO-archive-" + UUID().uuidString, isDirectory: true)
        let stage = work.appendingPathComponent("contents", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: work) }
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        for item in items {
            try Task.checkCancellation()
            try await FinderFileOperations.prepareCloudRead(item)
            _ = try FinderFileOperations.transfer(source: item, to: stage, move: false)
        }
        let archive = work.appendingPathComponent("result." + format.fileExtension)
        let compression = min(9, max(1, level))
        switch format {
        case .tarGzip:
            try await ArchiveEngine.run("/usr/bin/bsdtar", arguments: ["-czf", archive.path, "--options", "gzip:compression-level=\(compression)", "-C", stage.path, "."])
        case .sevenZip:
            try await ArchiveEngine.run("/usr/bin/bsdtar", arguments: ["-cf", archive.path, "--format=7zip", "--options", "7zip:compression-level=\(compression)", "-C", stage.path, "."])
        case .zip:
            try await ArchiveEngine.run("/usr/bin/ditto", arguments: ["-c", "-k", "--sequesterRsrc", "--zlibCompressionLevel", String(compression), stage.path, archive.path])
        default:
            throw ArchiveEngine.Failure(message: L10n.tr("format.requires.a.single.item"))
        }
        try Task.checkCancellation()
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?, operationError: Error?
        coordinator.coordinate(writingItemAt: destination, options: [], error: &coordinationError) { url in
            do {
                try Task.checkCancellation()
                // Publish a complete sibling without replacing an existing file.
                let partial = url.deletingLastPathComponent().appending(path: ".TAIO-\(UUID()).partial")
                try fm.copyItem(at: archive, to: partial)
                defer { try? fm.removeItem(at: partial) }
                try Task.checkCancellation()
                try fm.moveItem(at: partial, to: url)
            } catch { operationError = error }
        }
        if let error = coordinationError ?? operationError as NSError? { throw error }
        return destination
    }
}
