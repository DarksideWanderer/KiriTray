import Foundation

struct JunkScanRequest: Codable, Sendable {
    let locations: JunkLocations
    let folder: URL?
    let cutoff: Date
    let minimum: Int64
    let kinds: Set<JunkKind>
    // Only the host is guaranteed to have a complete GUI application list.
    var running: Set<String>?
}

struct RelatedFilesResult: Codable, Sendable {
    let files: [RelatedFile]
    let skipped: [String]
}

/// Only an opaque token crosses XPC for output. The host owns a fresh 0700
/// directory. Nothing in the read-only worker protocol accepts a command,
/// a user-chosen output path or a removal request.
struct WorkerScratch: Codable, Sendable {
    private let token: UUID
    init() { token = UUID() }
    var directory: URL {
        FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "TAIO-scan-" + token.uuidString, directoryHint: .isDirectory)
    }
    var file: URL { directory.appending(path: "index", directoryHint: .notDirectory) }
    func create() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }
    func clear() {
        _ = unlink(file.path)
        _ = rmdir(directory.path)
    }
}

enum FileWorkers {
    static func junk(_ request: JunkScanRequest,
                     progress: @escaping @Sendable (JunkScanner.Progress) -> Void) async throws -> JunkIndex {
        let scratch = WorkerScratch()
        try scratch.create()
        defer { scratch.clear() }
        var configured = request
        configured.running = JunkPolicy.runningOwners()
        let manifest: JunkIndex.Manifest = try await WorkerRequest.junk(configured, scratch).call { data in
            if let value = try? JSONDecoder().decode(JunkScanner.Progress.self, from: data) { progress(value) }
        }
        // Adopt the finished index before releasing the transfer directory.
        return try JunkIndex.open(scratch.file, manifest: manifest)
    }

    static func disk(_ url: URL, bookmarks: [Data]) async throws -> (DiskNode, Int) {
        let scratch = WorkerScratch()
        try scratch.create()
        defer { scratch.clear() }
        let count: Int = try await WorkerRequest.disk(url, bookmarks, scratch).call()
        return (try DiskSnapshot.read(from: scratch.file), count)
    }
}

/// Stream postorder records instead of encoding a recursive multi-megabyte
/// object graph into one XPC reply. Keep scan-time stamps for Trash validation.
enum DiskSnapshot {
    private struct Row: Codable {
        let url: URL
        let logical: Int64
        let allocated: Int64
        let modified: Date?
        let directory: Bool
        let children: Int
        let stamp: DiskStamp?
        let shared: Bool
        let complete: Bool
    }

    static func write(_ root: DiskNode, to file: URL, pulse: () -> Void) throws {
        try Data().write(to: file, options: .withoutOverwriting)
        let output = try FileHandle(forWritingTo: file)
        defer { try? output.close() }
        let encoder = JSONEncoder()
        var buffer = Data()
        func append(_ node: DiskNode) throws {
            try Task.checkCancellation()
            for child in node.children { try append(child) }
            let row = Row(url: node.url, logical: node.logicalSize, allocated: node.allocatedSize,
                          modified: node.modifiedAt, directory: node.isDirectory, children: node.children.count,
                          stamp: node.stamp, shared: node.sharedLink, complete: node.complete)
            buffer.append(try encoder.encode(row))
            buffer.append(10)
            if buffer.count >= 512 * 1024 {
                try output.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
                pulse()
            }
        }
        try append(root)
        try output.write(contentsOf: buffer)
    }

    static func read(from file: URL) throws -> DiskNode {
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        let decoder = JSONDecoder()
        var nodes: [DiskNode] = []
        var offset = data.startIndex
        while offset < data.endIndex {
            try Task.checkCancellation()
            guard let end = data[offset...].firstIndex(of: 10) else { throw CocoaError(.fileReadCorruptFile) }
            let row = try decoder.decode(Row.self, from: data[offset..<end])
            guard row.children >= 0, row.children <= nodes.count else { throw CocoaError(.fileReadCorruptFile) }
            let children = Array(nodes.suffix(row.children))
            nodes.removeLast(row.children)
            nodes.append(DiskNode(url: row.url, logicalSize: row.logical, allocatedSize: row.allocated,
                                  modifiedAt: row.modified, isDirectory: row.directory, children: children,
                                  stamp: row.stamp, sharedLink: row.shared, complete: row.complete))
            offset = end + 1
        }
        guard nodes.count == 1, let root = nodes.first else { throw CocoaError(.fileReadCorruptFile) }
        return root
    }
}
