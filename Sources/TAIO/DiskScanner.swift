import AppKit
import Foundation

private struct DiskFileID: Hashable {
    let device: dev_t
    let inode: ino_t
}

struct DiskStamp: Equatable, Codable, Sendable {
    let device: dev_t
    let inode: ino_t
    let changed: Int
    let nanos: Int

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        changed = info.st_ctimespec.tv_sec
        nanos = info.st_ctimespec.tv_nsec
    }
}

final class DiskNode: Identifiable, @unchecked Sendable {
    let id = UUID()
    let url: URL
    let logicalSize: Int64
    let allocatedSize: Int64
    let modifiedAt: Date?
    let isDirectory: Bool
    let children: [DiskNode]
    let stamp: DiskStamp?
    let sharedLink: Bool
    let complete: Bool

    init(url: URL, logicalSize: Int64, allocatedSize: Int64?, modifiedAt: Date?, isDirectory: Bool, children: [DiskNode],
         stamp: DiskStamp? = nil, sharedLink: Bool = false, complete: Bool = true) {
        self.url = url
        self.logicalSize = logicalSize
        self.allocatedSize = allocatedSize ?? logicalSize
        self.stamp = stamp
        self.sharedLink = sharedLink
        self.complete = complete
        self.modifiedAt = modifiedAt
        self.isDirectory = isDirectory
        self.children = children
    }

    var name: String { url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent }
    var size: Int64 { allocatedSize }

    var canTrash: Bool {
        guard complete, stamp != nil, url.path != "/" else { return false }
        return url.path != FileManager.default.homeDirectoryForCurrentUser.path
    }

    /// Validate children too: changing a file need not change the parent directory.
    private func matchesScan() -> Bool {
        var info = stat()
        guard complete, lstat(url.path, &info) == 0, DiskStamp(info) == stamp else { return false }
        if !isDirectory { return true }
        guard children.allSatisfy({ $0.matchesScan() }) else { return false }
        return lstat(url.path, &info) == 0 && DiskStamp(info) == stamp
    }

    func trashIfUnchanged(move: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws {
        let parent = url.deletingLastPathComponent()
        guard canTrash, parent.resolvingSymlinksInPath().standardizedFileURL.path == parent.standardizedFileURL.path,
              matchesScan() else {
            throw NSError(domain: "TAIO.Disk", code: 1, userInfo: [NSLocalizedDescriptionKey:
                L10n.tr("files.changed.are.protected.or.could.not.be")])
        }
        try move(url)
    }
}

enum DiskVisualization: String, CaseIterable, Identifiable {
    case treemap, sunburst, outline
    var id: String { rawValue }
    var title: String { switch self { case .treemap: L10n.tr("treemap"); case .sunburst: L10n.tr("sunburst"); case .outline: L10n.tr("folder") } }
    var symbol: String { switch self { case .treemap: "square.grid.3x3.fill"; case .sunburst: "circle.hexagongrid.fill"; case .outline: "list.bullet.indent" } }
}

@MainActor
final class DiskScanner: ObservableObject {
    @Published private(set) var root: DiskNode?
    @Published private(set) var isMoving = false
    @Published private(set) var isScanning = false
    @Published private(set) var inaccessibleCount = 0
    private(set) var fileAccessDenied = false
    @Published private(set) var errorMessage: String?
    @Published var visualization: DiskVisualization = .treemap
    @Published var selectedNode: DiskNode?

    private var scanTask: Task<Void, Never>?
    private var scanID = UUID()
    private var scanBookmarks: [Data] = []
    private let scanDirectory: (@Sendable (URL) throws -> (DiskNode, Int))?

    init(scanDirectory: (@Sendable (URL) throws -> (DiskNode, Int))? = nil) {
        self.scanDirectory = scanDirectory
    }

    func chooseAndScan() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.tr("scan")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        scan(url)
    }

    func scan(_ url: URL, bookmarks: [Data] = []) {
        scanTask?.cancel()
        let id = UUID()
        scanID = id
        isScanning = true
        errorMessage = nil
        let scanDirectory = self.scanDirectory
        scanTask = Task {
            do {
                let result: (DiskNode, Int)
                if let scanDirectory {
                    result = try await BackgroundWork.run {
                        let lease = FinderAccessLease(bookmarks: bookmarks)
                        defer { withExtendedLifetime(lease) {} }
                        return try scanDirectory(url)
                    }
                } else {
                    result = try await FileWorkers.disk(url, bookmarks: bookmarks)
                }
                guard scanID == id, !Task.isCancelled else { return }
                scanBookmarks = bookmarks
                replaceTree(with: result.0)
                inaccessibleCount = result.1
            } catch is CancellationError {
                // A replacement scan or explicit stop is expected.
            } catch {
                guard scanID == id, !Task.isCancelled else { return }
                fileAccessDenied = PermissionID.isAccessDenied(error)
                errorMessage = error.localizedDescription
            }
            guard scanID == id else { return }
            isScanning = false
            scanTask = nil
        }
    }

    func cancel() {
        scanTask?.cancel()
        scanID = UUID()
        scanTask = nil
        isScanning = false
    }

    /// Release both references to the tree. This never changes files on disk.
    func clearResult() {
        cancel()
        replaceTree(with: nil)
        scanBookmarks.removeAll()
        inaccessibleCount = 0
        errorMessage = nil
    }

    private func replaceTree(with newRoot: DiskNode?) {
        let previous = root
        root = newRoot
        selectedNode = newRoot
        // Releasing a large immutable tree can take tens of milliseconds.
        // Transfer our last reference to a worker. Views may still hold nodes.
        if let previous {
            DispatchQueue.global(qos: .utility).async { withExtendedLifetime(previous) {} }
        }
    }

    func reveal(_ node: DiskNode) { NSWorkspace.shared.activateFileViewerSelecting([node.url]) }

    func dismissError() { errorMessage = nil }

    func moveToTrash(_ node: DiskNode, completion: @escaping (Error?) -> Void) {
        guard !isMoving, !isScanning, selectedNode === node, let root else {
            let error = CocoaError(.userCancelled)
            completion(error)
            return
        }
        isMoving = true
        let bookmarks = scanBookmarks
        Task {
            defer { isMoving = false }
            do {
                try await BackgroundWork.run {
                    let lease = FinderAccessLease(bookmarks: bookmarks)
                    defer { withExtendedLifetime(lease) {} }
                    try node.trashIfUnchanged()
                }
                if self.root === root, !isScanning {
                    if node === root { clearResult() } else { scan(root.url, bookmarks: bookmarks) }
                }
                completion(nil)
            } catch {
                fileAccessDenied = PermissionID.isAccessDenied(error)
                errorMessage = error.localizedDescription
                completion(error)
            }
        }
    }

    nonisolated static func scanSynchronously(_ url: URL, pulse: () -> Void = {}) throws -> (DiskNode, Int) {
        var inaccessible = 0
        var links = Set<DiskFileID>()
        let canonical = url.path == "/" ? url : url.deletingLastPathComponent().resolvingSymlinksInPath()
            .appending(path: url.lastPathComponent, directoryHint: .notDirectory)
        var next = ContinuousClock.now + .seconds(1)
        let node = try buildNode(at: canonical, inaccessible: &inaccessible, links: &links) {
            if ContinuousClock.now >= next { pulse(); next = .now + .seconds(1) }
        }
        return (node, inaccessible)
    }

    nonisolated private static func buildNode(at url: URL, inaccessible: inout Int,
                                              links: inout Set<DiskFileID>, pulse: () -> Void) throws -> DiskNode {
        try Task.checkCancellation()
        pulse()
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            inaccessible += 1
            throw CocoaError(.fileReadUnknown)
        }
        let stamp = DiskStamp(info)
        let modified = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec))
        let type = info.st_mode & S_IFMT
        if type != S_IFDIR {
            // lstat never follows a symbolic link. Only multi-link files need
            // a set entry, so memory use is independent of ordinary file count.
            let shared = type == S_IFREG && info.st_nlink > 1
            let duplicate = shared && !links.insert(DiskFileID(device: stamp.device, inode: stamp.inode)).inserted
            return DiskNode(url: url, logicalSize: info.st_size,
                            allocatedSize: duplicate ? 0 : info.st_blocks * 512,
                            modifiedAt: modified, isDirectory: false, children: [], stamp: stamp,
                            sharedLink: shared, complete: type == S_IFREG || type == S_IFLNK)
        }
        let before = inaccessible
        let contents: [URL]
        do {
            contents = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
        } catch {
            inaccessible += 1
            return DiskNode(url: url, logicalSize: 0, allocatedSize: 0, modifiedAt: modified,
                            isDirectory: true, children: [], stamp: stamp, complete: false)
        }
        var children: [DiskNode] = []
        children.reserveCapacity(contents.count)
        for child in contents {
            do { children.append(try buildNode(at: child, inaccessible: &inaccessible, links: &links, pulse: pulse)) }
            catch is CancellationError { throw CancellationError() }
            catch { continue }
        }
        children.sort { $0.size > $1.size }
        return DiskNode(url: url, logicalSize: children.reduce(0) { $0 + $1.logicalSize },
                        allocatedSize: children.reduce(0) { $0 + $1.allocatedSize },
                        modifiedAt: modified, isDirectory: true, children: children, stamp: stamp,
                        complete: before == inaccessible && children.allSatisfy(\.complete))
    }
}
