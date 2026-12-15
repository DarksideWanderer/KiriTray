import AppKit

/// Keep identity and timestamps from the scan. A replacement at the same path
/// is never implicitly included in the user's confirmation.
struct FileSnapshot: Hashable, Sendable {
    let device: dev_t
    let inode: ino_t
    let modified: Int
    let nanos: Int
    let changed: Int
    let changeNanos: Int
    let bytes: Int64
    let allocated: Int64
    let singleFile: Bool
    let directory: Bool

    init?(_ url: URL) {
        var info = stat()
        guard url.isFileURL, lstat(url.path, &info) == 0 else { return nil }
        let type = info.st_mode & S_IFMT
        guard type == S_IFDIR || type == S_IFREG else { return nil }
        device = info.st_dev
        inode = info.st_ino
        modified = info.st_mtimespec.tv_sec
        nanos = info.st_mtimespec.tv_nsec
        changed = info.st_ctimespec.tv_sec
        changeNanos = info.st_ctimespec.tv_nsec
        bytes = info.st_size
        allocated = info.st_blocks * 512
        singleFile = type == S_IFREG && info.st_nlink == 1
        directory = type == S_IFDIR
    }
}

enum JunkKind: String, CaseIterable, Identifiable, Sendable {
    case cache, log, temporary, residual

    var title: String {
        switch self {
        case .cache: L10n.tr("caches")
        case .log: L10n.tr("logs")
        case .temporary: L10n.tr("temporary.files")
        case .residual: L10n.tr("possible.leftovers")
        }
    }
    var id: Self { self }
}

struct JunkCandidate: Identifiable, Sendable {
    let url: URL
    let root: URL
    let kind: JunkKind
    let snapshot: FileSnapshot
    var id: String { url.path }

    func isCurrent() -> Bool {
        let path = url.standardizedFileURL.path
        return snapshot.singleFile && path.hasPrefix(root.path + "/")
            && url.resolvingSymlinksInPath().standardizedFileURL.path == path && FileSnapshot(url) == snapshot
    }
}

struct JunkReport: Sendable {
    var items: [JunkCandidate] = []
    var unreadable = 0
    var excluded = 0
    var truncated = false
    var scanned = 0
    var matches = 0
    var bytesByKind: [JunkKind: Int64] = [:]
    var counts: [JunkKind: Int] = [:]
    var totalBytes: Int64 { bytesByKind.values.reduce(0, +) }

    mutating func removeMoved(_ ids: Set<String>) {
        for item in items where ids.contains(item.id) {
            bytesByKind[item.kind, default: 0] -= item.snapshot.allocated
            counts[item.kind, default: 0] -= 1
            matches -= 1
        }
        items.removeAll { ids.contains($0.id) }
        truncated = matches > items.count
    }

    static func bulkIDs(_ items: [JunkCandidate]) -> Set<String> {
        Set(items.lazy.filter { $0.kind != .residual }.map(\.id))
    }

    // Until the scan finishes, keep the smallest retained entry at index zero.
    // A large later directory can displace small files without retaining all URLs.
    mutating func retain(_ candidate: JunkCandidate, limit: Int) {
        matches += 1
        bytesByKind[candidate.kind, default: 0] += candidate.snapshot.allocated
        counts[candidate.kind, default: 0] += 1
        truncated = matches > limit
        guard limit > 0 else { return }
        if items.count < limit {
            items.append(candidate)
            var i = items.count - 1
            while i > 0 {
                let parent = (i - 1) / 2
                guard items[i].snapshot.allocated < items[parent].snapshot.allocated else { break }
                items.swapAt(i, parent)
                i = parent
            }
            return
        }
        guard candidate.snapshot.allocated > items[0].snapshot.allocated else { return }
        items[0] = candidate
        var i = 0
        while 2 * i + 1 < items.count {
            var child = 2 * i + 1
            if child + 1 < items.count, items[child + 1].snapshot.allocated < items[child].snapshot.allocated { child += 1 }
            guard items[child].snapshot.allocated < items[i].snapshot.allocated else { break }
            items.swapAt(child, i)
            i = child
        }
    }
}

enum JunkScanner {
    struct Root: Sendable {
        let url: URL
        let kind: JunkKind?
    }

    static var standardRoots: [Root] {
        let library = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library")
        return [Root(url: library.appending(path: "Caches"), kind: .cache),
                Root(url: library.appending(path: "Logs"), kind: .log),
                Root(url: FileManager.default.temporaryDirectory, kind: .temporary)]
    }

    // In a user-picked directory only consider explicitly named log/temp
    // files. A random document in a folder named "Cache" is not sufficient.
    static func classify(_ url: URL, root: Root, missing: Set<String>) -> JunkKind? {
        if root.kind == .cache {
            let component = url.pathComponents.dropFirst(root.url.pathComponents.count).first ?? ""
            if missing.contains(component) { return .residual }
        }
        if let kind = root.kind { return kind }
        switch url.pathExtension.lowercased() {
        case "tmp", "temp": return .temporary
        case "log": return .log
        default:
            let ext = url.pathExtension.lowercased()
            if url.deletingPathExtension().pathExtension.lowercased() == "log",
               ["gz", "xz", "bz2"].contains(ext) || (!ext.isEmpty && ext.utf8.allSatisfy({ (48...57).contains($0) })) { return .log }
            return nil
        }
    }

    struct Progress: Sendable {
        let scanned: Int
        let matches: Int
        let bytes: Int64
        let folder: String
    }

    static func scan(roots: [Root], cutoff: Date, limit: Int = 5_000,
                     minimumBytes: Int64 = 0, kinds: Set<JunkKind> = Set(JunkKind.allCases),
                     progress: (@Sendable (Progress) -> Void)? = nil,
                     installed: @Sendable (String) -> Bool = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }) throws -> JunkReport {
        var report = JunkReport()
        let fm = FileManager.default
        var lastProgress = ContinuousClock.now
        for source in roots {
            if let kind = source.kind, !kinds.contains(kind), !(kind == .cache && kinds.contains(.residual)) { continue }
            try Task.checkCancellation()
            guard FileSnapshot(source.url)?.directory == true else { report.unreadable += 1; continue }
            let root = Root(url: source.url.resolvingSymlinksInPath().standardizedFileURL, kind: source.kind)
            guard let device = FileSnapshot(root.url)?.device,
                  let files = fm.enumerator(at: root.url, includingPropertiesForKeys: [.isSymbolicLinkKey, .isPackageKey],
                        options: [.skipsPackageDescendants, .skipsHiddenFiles],
                        errorHandler: { _, _ in report.unreadable += 1; return true }) else {
                report.unreadable += 1
                continue
            }
            var missing = Set<String>()
            for case let entry as URL in files {
                try Task.checkCancellation()
                report.scanned += 1
                if let progress, report.scanned == 1 ||
                    (report.scanned.isMultiple(of: 128) && lastProgress.duration(to: .now) >= .milliseconds(200)) {
                    lastProgress = .now
                    progress(Progress(scanned: report.scanned, matches: report.matches, bytes: report.totalBytes,
                                      folder: root.url.lastPathComponent))
                }
                // Foundation can enumerate /var through /private/var. Apply
                // the same normalization to roots, candidates and rechecks.
                let url = entry.standardizedFileURL
                guard let metadata = FileSnapshot(url) else {
                    // A symlink is a leaf. Calling skipDescendants on it can
                    // suppress the next sibling directory on macOS.
                    report.excluded += 1
                    continue
                }
                guard metadata.device == device else {
                    if metadata.directory { files.skipDescendants() }
                    report.excluded += 1
                    continue
                }
                if metadata.directory {
                    if root.kind == .cache, files.level == 1 {
                        let name = url.lastPathComponent
                        if name.split(separator: ".").count >= 3, !name.hasPrefix("com.apple."),
                           !installed(name) { missing.insert(name) }
                    }
                    continue
                }
                guard metadata.singleFile, metadata.allocated >= max(1, minimumBytes), Double(metadata.modified) < cutoff.timeIntervalSince1970,
                      let kind = classify(url, root: root, missing: missing), kinds.contains(kind) else {
                    report.excluded += 1
                    continue
                }
                report.retain(JunkCandidate(url: url, root: root.url, kind: kind, snapshot: metadata), limit: limit)
            }
        }
        report.items.sort { $0.snapshot.allocated > $1.snapshot.allocated }
        return report
    }

    struct TrashResult: Sendable {
        var moved = Set<String>()
        var failed = [String]()
    }

    static func moveToTrash(_ items: [JunkCandidate],
                            move: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) -> TrashResult {
        var result = TrashResult()
        for item in items {
            guard item.isCurrent() else {
                result.failed.append(L10n.tr("changed.scan.again", "\(item.url.lastPathComponent)"))
                continue
            }
            do { try move(item.url); result.moved.insert(item.id) }
            catch { result.failed.append("\(item.url.lastPathComponent) · \(error.localizedDescription)") }
        }
        return result
    }
}
