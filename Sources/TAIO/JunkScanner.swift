import AppKit

/// Keep identity and timestamps from the scan. A replacement at the same path
/// is never implicitly included in the user's confirmation.
struct FileSnapshot: Hashable, Sendable, Codable {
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
}

extension FileSnapshot {
    init?(_ url: URL) {
        var info = stat()
        guard url.isFileURL, lstat(url.path, &info) == 0 else { return nil }
        self.init(info)
    }

    init?(_ info: stat) {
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

enum JunkKind: Int, CaseIterable, Identifiable, Sendable, Codable {
    case cache, browser, log, temporary, developer, installer, residual, system, trash

    var title: String {
        switch self {
        case .cache: L10n.tr("caches")
        case .browser: L10n.tr("junk.browser")
        case .log: L10n.tr("logs")
        case .temporary: L10n.tr("temporary.files")
        case .developer: L10n.tr("junk.developer")
        case .installer: L10n.tr("junk.installers")
        case .residual: L10n.tr("possible.leftovers")
        case .system: L10n.tr("junk.system")
        case .trash: L10n.tr("junk.bin")
        }
    }
    var symbol: String {
        switch self {
        case .cache: "square.stack.3d.up"
        case .browser: "globe"
        case .log: "doc.text"
        case .temporary: "clock"
        case .developer: "hammer"
        case .installer: "shippingbox"
        case .residual: "questionmark.folder"
        case .system: "gearshape"
        case .trash: "trash"
        }
    }
    var id: Self { self }
}

enum JunkRisk: Int, CaseIterable, Sendable, Codable {
    case recommended, review, protected

    var title: String {
        switch self {
        case .recommended: L10n.tr("junk.recommended")
        case .review: L10n.tr("junk.review")
        case .protected: L10n.tr("junk.protected")
        }
    }
}

enum JunkReason: Int, Sendable, Codable {
    case stale, manual, recent, running, sensitive, readOnly, package

    var risk: JunkRisk {
        switch self {
        case .stale: .recommended
        case .manual: .review
        default: .protected
        }
    }
    var title: String {
        switch self {
        case .stale: L10n.tr("junk.stale")
        case .manual: L10n.tr("junk.manual")
        case .recent: L10n.tr("junk.recent")
        case .running: L10n.tr("junk.running")
        case .sensitive: L10n.tr("junk.sensitive")
        case .readOnly: L10n.tr("junk.readonly")
        case .package: L10n.tr("junk.package")
        }
    }
}

struct JunkGroup: Hashable, Sendable, Codable {
    let kind: JunkKind
    let owner: String
}

struct JunkSize: Sendable, Equatable, Codable {
    var count = 0
    var bytes: Int64 = 0

    mutating func add(_ size: Int64, count delta: Int = 1) {
        count += delta
        bytes += size * Int64(delta)
    }
}

struct JunkSummary: Sendable, Codable {
    var total = JunkSize()
    var risks = [JunkRisk: JunkSize]()
    var recommended: JunkSize { risks[.recommended, default: JunkSize()] }
    var selectable: JunkSize {
        let blocked = risks[.protected] ?? JunkSize()
        return JunkSize(count: total.count - blocked.count, bytes: total.bytes - blocked.bytes)
    }

    mutating func add(_ item: JunkCandidate, count: Int) {
        total.add(item.snapshot.allocated, count: count)
        risks[item.reason.risk, default: JunkSize()].add(item.snapshot.allocated, count: count)
    }
}

struct JunkCandidate: Identifiable, Sendable, Codable {
    let path: String
    let root: URL
    let group: JunkGroup
    let reason: JunkReason
    let snapshot: FileSnapshot
    var rowID: Int64 = 0
    var url: URL { URL(fileURLWithPath: path, isDirectory: false) }
    var kind: JunkKind { group.kind }
    var id: String { path }

    func isCurrent() -> Bool {
        snapshot.singleFile && path.hasPrefix(root.path + "/")
            && url.resolvingSymlinksInPath().standardizedFileURL.path == path && FileSnapshot(url) == snapshot
    }
}

struct JunkReport: Sendable, Codable {
    var items: [JunkCandidate] = []
    var unreadable = 0
    var activityUnavailable = false
    var excluded = 0
    var truncated = false
    var scanned = 0
    var summary = JunkSummary()
    var groups = [JunkGroup: JunkSummary]()
    var categories = [JunkKind: JunkSummary]()
    var matches: Int { summary.total.count }
    var totalBytes: Int64 { summary.total.bytes }
    var counts: [JunkKind: Int] { categories.mapValues(\.total.count) }

    mutating func record(_ item: JunkCandidate, count: Int) {
        summary.add(item, count: count)
        categories[item.kind, default: JunkSummary()].add(item, count: count)
        groups[item.group, default: JunkSummary()].add(item, count: count)
    }

    mutating func removeMoved(_ ids: Set<String>) {
        for item in items where ids.contains(item.id) { record(item, count: -1) }
        items.removeAll { ids.contains($0.id) }
        truncated = matches > items.count
    }

    static func bulkIDs(_ items: [JunkCandidate]) -> Set<String> {
        Set(items.lazy.filter { $0.reason.risk == .recommended }.map(\.id))
    }

    // Until the scan finishes, keep the smallest retained entry at index zero.
    // A large later directory can displace small files without retaining all URLs.
    mutating func retain(_ candidate: JunkCandidate, limit: Int) {
        record(candidate, count: 1)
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
    struct Progress: Sendable, Codable {
        let scanned: Int
        let matches: Int
        let bytes: Int64
        let folder: String
    }

    /// Stream each match to an optional index. Callers needing only totals or
    /// a small sample don't have to build an index at all.
    static func scan(roots: [Root], cutoff: Date = .distantFuture, limit: Int = 5_000,
                     minimumBytes: Int64 = 0, kinds: Set<JunkKind> = Set(JunkKind.allCases),
                     progress: (@Sendable (Progress) -> Void)? = nil,
                     installed: (String) -> Bool = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil },
                     running: Set<String>? = JunkPolicy.runningOwners(), now: Date = Date(),
                     visit: ((JunkCandidate) throws -> Void)? = nil) throws -> JunkReport {
        var report = JunkReport()
        report.activityUnavailable = running == nil
        var lastProgress = ContinuousClock.now
        var seen = Set<String>()
        let minimum = max(1, minimumBytes)
        let threshold = cutoff.timeIntervalSince1970
        let timestamp = now.timeIntervalSince1970

        func makeScope(for root: Root, name: String, directory: Bool) -> Scope {
            let kind = root.kind ?? .temporary
            let owner = root.owner ?? (directory ? name : root.url.lastPathComponent)
            if kind == .cache {
                if let known = Scope.knownCache(owner) { return known }
                if root.owner == nil, directory, owner.split(separator: ".").count >= 3,
                   !owner.hasPrefix("com.apple."), !installed(owner) {
                    return Scope(kind: .residual, owner: owner)
                }
            }
            return Scope(kind: kind, owner: owner)
        }

        // Walk relative to open directory descriptors, without following links.
        // Avoid repeated URL normalization and package lookups for every leaf.
        func walk(_ fd: Int32, path: String, root: Root, device: dev_t, depth: Int,
                  parent: Scope?, blocked: JunkReason?) throws {
            guard depth <= 128, let dir = fdopendir(fd) else {
                close(fd)
                report.unreadable += 1
                return
            }
            defer { closedir(dir) }
            try Task.checkCancellation()
            while true {
                errno = 0
                guard let ptr = readdir(dir) else {
                    if errno != 0 { report.unreadable += 1 }
                    break
                }
                let name = withUnsafePointer(to: &ptr.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(ptr.pointee.d_namlen) + 1) { String(validatingCString: $0) }
                }
                guard let name, name != ".", name != ".." else { continue }
                report.scanned += 1
                if report.scanned == 1 || report.scanned.isMultiple(of: 256) {
                    try Task.checkCancellation()
                    if let progress, report.scanned == 1 || lastProgress.duration(to: .now) >= .milliseconds(180) {
                        lastProgress = .now
                        progress(Progress(scanned: report.scanned, matches: report.matches,
                                          bytes: report.totalBytes, folder: root.url.lastPathComponent))
                    }
                }
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                    if errno != ENOENT { report.unreadable += 1 }
                    continue
                }
                guard info.st_dev == device, let meta = FileSnapshot(info) else {
                    report.excluded += 1
                    continue
                }
                let folded = name.lowercased()
                let hidden = name.hasPrefix(".") || info.st_flags & UInt32(UF_HIDDEN) != 0
                if root.kind == nil && hidden { report.excluded += 1; continue }
                if root.kind == .installer && depth == 0 &&
                    !(folded.hasSuffix(".dmg") || folded.hasSuffix(".pkg") || folded.hasSuffix(".mpkg")) { continue }
                var scope = parent ?? makeScope(for: root, name: name, directory: meta.directory)
                if depth == 1 && scope.owner == "Google" && folded == "chrome" && root.kind == .cache {
                    scope = Scope(kind: .browser, owner: "Google Chrome")
                }
                let full = path == "/" ? "/" + name : path + "/" + name
                if meta.directory {
                    let package = blocked == nil && (root.kind != .trash && root.kind != .system)
                        && JunkPolicy.packageDirectory(folded, path: full)
                    if root.kind == nil && (package || JunkPolicy.privateDirectories.contains(folded)) {
                        report.excluded += 1
                        continue
                    }
                    let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard child >= 0 else { report.unreadable += 1; continue }
                    var opened = stat()
                    guard fstat(child, &opened) == 0, opened.st_dev == device, opened.st_ino == meta.inode else {
                        close(child)
                        report.unreadable += 1
                        continue
                    }
                    let systemFolder = root.kind == nil && depth == 0 && path == "/" && JunkPolicy.systemFolders.contains(folded)
                    let protection = blocked ?? (package ? .package : hidden || systemFolder || JunkPolicy.sensitive(folded) ? .sensitive : nil)
                    try walk(child, path: full, root: root, device: device, depth: depth + 1,
                             parent: scope, blocked: protection)
                    continue
                }
                guard meta.singleFile, meta.allocated >= minimum, Double(meta.modified) < threshold,
                      let kind = root.kind == nil ? JunkPolicy.customKind(folded) : scope.kind,
                      kinds.contains(kind) else {
                    report.excluded += 1
                    continue
                }
                let immutable = info.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND) != 0
                let reason = JunkPolicy.reason(kind: kind, name: folded, age: timestamp - Double(meta.modified),
                                               custom: root.kind == nil,
                                               blocked: blocked ?? (hidden || immutable ? .sensitive : nil),
                                               running: running?.contains(scope.owner.lowercased()) ?? true)
                let group = JunkGroup(kind: kind, owner: scope.owner)
                let item = JunkCandidate(path: full, root: root.url, group: group, reason: reason, snapshot: meta)
                try visit?(item)
                report.retain(item, limit: limit)
            }
        }

        for source in roots.sorted(by: { $0.url.path.count < $1.url.path.count }) {
            try Task.checkCancellation()
            if let kind = source.kind {
                if kind == .cache {
                    if kinds.isDisjoint(with: [.cache, .residual, .browser, .developer]) { continue }
                } else if !kinds.contains(kind) { continue }
            }
            guard source.url.isFileURL, let original = FileSnapshot(source.url), original.directory else {
                report.unreadable += 1
                continue
            }
            let url = source.url.resolvingSymlinksInPath().standardizedFileURL
            let path = url.path
            guard !seen.contains(where: { path == $0 || path.hasPrefix($0 == "/" ? "/" : $0 + "/") }) else { continue }
            let root = Root(url: url, kind: source.kind, owner: source.owner)
            // Check the original components for links without comparing spelling.
            // APFS may return "cache" for a successful lookup of "Cache".
            let requestedPath = source.kind == nil ? path : source.url.path
            // Foundation shortens /private/var and /private/tmp even after
            // resolving links. Expand only these two system aliases.
            let expand = ["/var", "/tmp"].contains { requestedPath == $0 || requestedPath.hasPrefix($0 + "/") }
            let physicalPath = expand ? "/private" + requestedPath : requestedPath
            let fd = open(physicalPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard fd >= 0 else { report.unreadable += 1; continue }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_dev == original.device, info.st_ino == original.inode else {
                close(fd)
                report.unreadable += 1
                continue
            }
            seen.insert(path)
            let protectedRoot = root.kind == nil && JunkPolicy.protectedCustomRoot(url)
            try walk(fd, path: path, root: root, device: info.st_dev, depth: 0,
                     parent: nil, blocked: protectedRoot ? .sensitive : nil)
        }
        report.items.sort { $0.snapshot.allocated > $1.snapshot.allocated }
        return report
    }

    struct TrashResult {
        var moved = Set<String>()
        var failed = [String]()
    }

    static func trash(_ item: JunkCandidate, running: Set<String>?,
                      move: (URL) throws -> Void) throws {
        guard let running, item.reason.risk != .protected,
              !running.contains(item.group.owner.lowercased()), item.isCurrent() else {
            throw CocoaError(.fileWriteNoPermission)
        }
        try move(item.url)
    }

    static func moveToTrash(_ items: [JunkCandidate], running: Set<String>? = JunkPolicy.runningOwners(),
                            move: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) -> TrashResult {
        var result = TrashResult()
        for item in items {
            do {
                try trash(item, running: running, move: move)
                result.moved.insert(item.id)
            } catch { result.failed.append(L10n.tr("changed.scan.again", item.url.lastPathComponent)) }
        }
        return result
    }
}
