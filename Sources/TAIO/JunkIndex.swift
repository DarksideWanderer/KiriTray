import Foundation
import SQLite3

/// UI data for one scan. SQLite's empty filename creates a private temporary
/// database, removed on close. A small page cache bounds memory independently
/// of the number of matching files. No file contents enter the index.
final class JunkIndex: @unchecked Sendable {
    struct Filter: Hashable, Sendable {
        var kind: JunkKind?
        var group: JunkGroup?
        var risk: JunkRisk?
        var query = ""
        var oldestFirst = false
        var page = 0
    }

    struct Page: Sendable {
        static let capacity = 200
        var items: [JunkCandidate] = []
        var hasMore = false
    }

    struct Removal: Sendable {
        var moved = 0
        var skipped = 0
        var stopped = false
    }

    private let db: OpaquePointer
    private var rootIDs = [URL: Int]()
    private var roots = [URL]()
    private var groupIDs = [JunkGroup: Int]()
    private var groups = [JunkGroup]()
    private(set) var report = JunkReport()

    // Only the builder writes. Once returned, tables and the Swift lookup
    // arrays are immutable. Concurrent page readers have independent cursors.
    struct Manifest: Codable, Sendable {
        let report: JunkReport
        let groups: [JunkGroup]
        let roots: [URL]
    }

    var manifest: Manifest { Manifest(report: report, groups: groups, roots: roots) }

    static func open(_ file: URL, manifest: Manifest) throws -> JunkIndex {
        let reader = try JunkIndex(file: file, readOnly: true)
        let index = try JunkIndex()
        try index.execute("PRAGMA cache_size = -2048; PRAGMA temp_store = FILE; PRAGMA journal_mode = OFF;")
        // macOS may reject further reads from a database unlinked after open.
        // Copy pages into SQLite's anonymous temporary database, in bounded chunks.
        guard let backup = sqlite3_backup_init(index.db, "main", reader.db, "main") else { throw index.failure() }
        defer { sqlite3_backup_finish(backup) }
        while true {
            try Task.checkCancellation()
            let status = sqlite3_backup_step(backup, 256)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_OK else { throw index.failure() }
        }
        index.groups = manifest.groups
        index.roots = manifest.roots
        index.groupIDs = Dictionary(uniqueKeysWithValues: manifest.groups.enumerated().map { ($1, $0) })
        index.report = manifest.report
        return index
    }

    private init(file: URL? = nil, readOnly: Bool = false) throws {
        var handle: OpaquePointer?
        let access = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        let flags = access | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_PRIVATECACHE | SQLITE_OPEN_NOFOLLOW
        // Foundation abbreviates /private/var to /var. SQLite's NOFOLLOW
        // checks parent components as well as the database itself.
        let path = file?.path ?? ""
        let physical = path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" + path : path
        guard sqlite3_open_v2(physical, &handle, flags, nil) == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw CocoaError(.fileWriteUnknown)
        }
        db = handle
    }

    deinit { sqlite3_close_v2(db) }

    private func statement(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw failure() }
        return stmt
    }

    private func failure() -> NSError {
        NSError(domain: "TAIO.JunkIndex", code: Int(sqlite3_errcode(db)),
                userInfo: [NSLocalizedDescriptionKey: L10n.tr("junk.index.error", String(cString: sqlite3_errmsg(db)))])
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }

    private func bind(_ value: String, to stmt: OpaquePointer) throws {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(stmt, 1, value, -1, transient) == SQLITE_OK else { throw failure() }
    }

    static func build(plan: JunkLocations.Plan, file: URL? = nil, cutoff: Date = .distantFuture, minimumBytes: Int64 = 0,
                      kinds: Set<JunkKind> = Set(JunkKind.allCases),
                      running: Set<String>? = JunkPolicy.runningOwners(),
                      progress: (@Sendable (JunkScanner.Progress) -> Void)? = nil) throws -> JunkIndex {
        let index = try JunkIndex(file: file)
        try index.execute("""
            PRAGMA cache_size = -2048;
            PRAGMA temp_store = FILE;
            PRAGMA journal_mode = OFF;
            PRAGMA synchronous = OFF;
            CREATE TABLE files(path TEXT, root INTEGER, owner INTEGER, kind INTEGER, reason INTEGER,
              size INTEGER, modified INTEGER, nanos INTEGER, changed INTEGER, changeNanos INTEGER,
              device INTEGER, inode INTEGER, logical INTEGER);
            BEGIN;
            """)
        let insert = try index.statement("INSERT INTO files VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)")
        defer { sqlite3_finalize(insert) }
        index.report = try JunkScanner.scan(roots: plan.roots, cutoff: cutoff, limit: 0, minimumBytes: minimumBytes,
                                           kinds: kinds, progress: progress, running: running, visit: { item in
            try index.insert(item, into: insert)
        })
        index.report.unreadable += plan.inaccessible
        index.report.truncated = false
        try Task.checkCancellation()
        try index.execute("COMMIT; CREATE INDEX byOwner ON files(owner, size DESC);")
        return index
    }

    private func insert(_ item: JunkCandidate, into stmt: OpaquePointer) throws {
        let root = rootIDs[item.root] ?? roots.count
        if root == roots.count { rootIDs[item.root] = root; roots.append(item.root) }
        let owner = groupIDs[item.group] ?? groups.count
        if owner == groups.count { groupIDs[item.group] = owner; groups.append(item.group) }
        let s = item.snapshot
        sqlite3_reset(stmt)
        try bind(item.path, to: stmt)
        let values = [Int64(root), Int64(owner), Int64(item.kind.rawValue), Int64(item.reason.rawValue),
                      s.allocated, Int64(s.modified), Int64(s.nanos), Int64(s.changed), Int64(s.changeNanos),
                      Int64(s.device), Int64(bitPattern: s.inode), s.bytes]
        for (i, value) in values.enumerated() {
            guard sqlite3_bind_int64(stmt, Int32(i + 2), value) == SQLITE_OK else { throw failure() }
        }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw failure() }
    }

    private func decode(_ stmt: OpaquePointer) throws -> JunkCandidate {
        func number(_ i: Int32) -> Int64 { sqlite3_column_int64(stmt, i) }
        let root = Int(number(1)), owner = Int(number(2))
        guard let raw = sqlite3_column_text(stmt, 0), roots.indices.contains(root), groups.indices.contains(owner),
              let reason = JunkReason(rawValue: Int(number(4))) else { throw failure() }
        let snapshot = FileSnapshot(device: dev_t(number(10)), inode: UInt64(bitPattern: number(11)),
                                    modified: Int(number(6)), nanos: Int(number(7)),
                                    changed: Int(number(8)), changeNanos: Int(number(9)),
                                    bytes: number(12), allocated: number(5), singleFile: true, directory: false)
        return JunkCandidate(path: String(cString: raw), root: roots[root], group: groups[owner],
                             reason: reason, snapshot: snapshot)
    }

    private func read(_ filter: Filter, paginated: Bool, _ body: (JunkCandidate) throws -> Bool) throws {
        var predicates = ["1"]
        if let group = filter.group {
            guard let owner = groupIDs[group] else { return }
            predicates.append("owner = \(owner)")
        }
        if let kind = filter.kind { predicates.append("kind = \(kind.rawValue)") }
        switch filter.risk {
        case .recommended: predicates.append("reason = \(JunkReason.stale.rawValue)")
        case .review: predicates.append("reason = \(JunkReason.manual.rawValue)")
        case .protected: predicates.append("reason NOT IN (\(JunkReason.stale.rawValue),\(JunkReason.manual.rawValue))")
        case nil: break
        }
        if !filter.query.isEmpty { predicates.append("instr(lower(path), lower(?)) > 0") }
        var sql = "SELECT * FROM files WHERE " + predicates.joined(separator: " AND ")
        if paginated {
            sql += filter.oldestFirst ? " ORDER BY modified, rowid" : " ORDER BY size DESC, rowid"
            sql += " LIMIT \(Page.capacity + 1) OFFSET \(max(0, filter.page) * Page.capacity)"
        }
        let stmt = try statement(sql)
        defer { sqlite3_finalize(stmt) }
        if !filter.query.isEmpty { try bind(filter.query, to: stmt) }
        while true {
            if Task.isCancelled { return }
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: if try !body(decode(stmt)) { return }
            case SQLITE_DONE: return
            default: throw failure()
            }
        }
    }

    func page(_ filter: Filter) throws -> Page {
        var page = Page()
        try read(filter, paginated: true) { item in
            if page.items.count == Page.capacity { page.hasMore = true; return false }
            page.items.append(item)
            return true
        }
        try Task.checkCancellation()
        return page
    }

    func summary(_ filter: Filter) -> JunkSummary {
        if let group = filter.group { return report.groups[group] ?? JunkSummary() }
        if let kind = filter.kind { return report.categories[kind] ?? JunkSummary() }
        return report.summary
    }

    enum Selection: Sendable {
        case individual([JunkCandidate])
        case recommended(Filter)
    }

    /// Bulk confirmation spans the original snapshot, never a fresh scan.
    /// Revalidate each file just before moving it, including any app that
    /// started after the results were displayed.
    func remove(_ selection: Selection, progress: @Sendable (Int) -> Void = { _ in },
                running: () -> Set<String>? = JunkPolicy.runningOwners,
                move: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws -> Removal {
        var result = Removal()
        var active = running()
        var refreshed = ContinuousClock.now
        var updated = ContinuousClock.now
        func apply(_ item: JunkCandidate) -> Bool {
            guard !Task.isCancelled else { return false }
            if refreshed.duration(to: .now) > .seconds(1) {
                active = running()
                refreshed = .now
            }
            do {
                try autoreleasepool { try JunkScanner.trash(item, running: active, move: move) }
                result.moved += 1
            } catch { result.skipped += 1 }
            if updated.duration(to: .now) >= .milliseconds(200) {
                progress(result.moved + result.skipped)
                updated = .now
            }
            return true
        }
        switch selection {
        case .individual(let items):
            for item in items { if !apply(item) { break } }
        case .recommended(let filter):
            guard filter.query.isEmpty, filter.risk == .recommended else { throw CocoaError(.fileWriteNoPermission) }
            try read(filter, paginated: false, apply)
        }
        result.stopped = Task.isCancelled
        return result
    }
}
