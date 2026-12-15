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

        var showsFiles: Bool { group != nil || risk != nil || !query.isEmpty }
    }

    struct Page: Sendable {
        static let capacity = 200
        var items: [JunkCandidate] = []
        var hasMore = false
        var checked = Set<Int64>()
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
    // Readers and writes run off the UI thread. Publishing a small summary
    // must never wait for filesystem operations or a long SQLite query.
    private let operations = NSLock()
    private let summaryLock = NSLock()
    private var totals = JunkReport()
    private(set) var report: JunkReport {
        get { summaryLock.withLock { totals } }
        set { summaryLock.withLock { totals = newValue } }
    }
    private var revision = UUID()

    // Group and root identifiers remain stable for the lifetime of a scan.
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
        var flags = access | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_PRIVATECACHE
        // SQLite chooses the database and journal paths for an empty filename.
        // On macOS, NOFOLLOW there can fail with ELOOP when a large update
        // spills the rollback journal to disk. Keep it for every supplied path.
        if file != nil { flags |= SQLITE_OPEN_NOFOLLOW }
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
              device INTEGER, inode INTEGER, logical INTEGER, checked INTEGER);
            BEGIN;
            """)
        let insert = try index.statement("INSERT INTO files VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,NULL)")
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
                             reason: reason, snapshot: snapshot, rowID: number(14))
    }

    // Page numbers and sorting only affect presentation. The same constraints
    // are used for listing, marking, confirmation and the actual file moves.
    private func predicate(_ filter: Filter) -> String {
        var parts = ["1"]
        if let group = filter.group {
            parts.append("owner = \(groupIDs[group] ?? -1)")
        }
        if let kind = filter.kind { parts.append("kind = \(kind.rawValue)") }
        switch filter.risk {
        case .recommended: parts.append("reason = \(JunkReason.stale.rawValue)")
        case .review: parts.append("reason = \(JunkReason.manual.rawValue)")
        case .protected: parts.append("NOT (\(eligible))")
        case nil: break
        }
        if !filter.query.isEmpty { parts.append("instr(lower(path), lower(?)) > 0") }
        return parts.joined(separator: " AND ")
    }

    private var eligible: String {
        "reason IN (\(JunkReason.stale.rawValue),\(JunkReason.manual.rawValue))"
    }

    private func rows(_ sql: String, filter: Filter, _ body: (OpaquePointer) throws -> Void) throws {
        let stmt = try statement(sql)
        defer { sqlite3_finalize(stmt) }
        if !filter.query.isEmpty { try bind(filter.query, to: stmt) }
        while !Task.isCancelled {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: try body(stmt)
            case SQLITE_DONE: return
            default: throw failure()
            }
        }
    }

    private func loadPage(_ filter: Filter) throws -> Page {
        let order = filter.oldestFirst ? "modified, rowid" : "size DESC, rowid"
        let offset = max(0, filter.page) * Page.capacity
        var page = Page()
        try rows("""
            SELECT *,rowid FROM files WHERE \(predicate(filter)) ORDER BY \(order)
            LIMIT \(Page.capacity + 1) OFFSET \(offset)
            """, filter: filter) { stmt in
            if page.items.count == Page.capacity { page.hasMore = true; return }
            let file = try decode(stmt)
            page.items.append(file)
            if sqlite3_column_int(stmt, 13) == 1 { page.checked.insert(file.rowID) }
        }
        try Task.checkCancellation()
        return page
    }

    func page(_ filter: Filter) throws -> Page {
        try operations.withLock { try loadPage(filter) }
    }

    func summary(_ filter: Filter) -> JunkSummary {
        if let group = filter.group { return report.groups[group] ?? JunkSummary() }
        if let kind = filter.kind { return report.categories[kind] ?? JunkSummary() }
        return report.summary
    }

    struct Choice: Sendable {
        var manual = false
        var selected = JunkSize()
        var review = 0

        mutating func record(checked: Bool, count: Int, bytes: Int64, reason: JunkReason) {
            manual = true
            if checked {
                selected.count += count
                selected.bytes += bytes
                if reason == .manual { review += count }
            }
        }
    }

    struct Selection: Sendable {
        fileprivate let revision: UUID
        let scope: Filter
        let automatic: Bool
        let size: JunkSize
        let review: Int
    }

    struct Listing: Sendable {
        var filter: Filter
        var page = Page()
        var groups = [JunkGroup: Choice]()
        var categories = [JunkKind: Choice]()
        var choice = Choice()
        var selectable = 0
        var selection: Selection?
    }

    /// NULL = untouched, 1 = explicitly checked, 0 = explicitly unchecked.
    /// An explicit empty selection never enables the recommendation fallback.
    func listing(_ filter: Filter) throws -> Listing {
        try operations.withLock {
            try Task.checkCancellation()
            var result = Listing(filter: filter)
            let summary = summary(filter)
            var recommended = summary.recommended
            if filter.showsFiles {
                var count = 0
                recommended = JunkSize()
                try rows("""
                    SELECT reason, checked, COUNT(*), SUM(size) FROM files
                    WHERE \(predicate(filter)) GROUP BY reason, checked
                    """, filter: filter) { stmt in
                    guard let reason = JunkReason(rawValue: Int(sqlite3_column_int(stmt, 0))) else { throw failure() }
                    let n = Int(sqlite3_column_int64(stmt, 2)), bytes = sqlite3_column_int64(stmt, 3)
                    count += n
                    if reason.risk != .protected { result.selectable += n }
                    if reason == .stale { recommended.count += n; recommended.bytes += bytes }
                    if sqlite3_column_type(stmt, 1) != SQLITE_NULL {
                        result.choice.record(checked: sqlite3_column_int(stmt, 1) == 1, count: n, bytes: bytes, reason: reason)
                    }
                }
                result.filter.page = min(max(0, filter.page), max(0, count - 1) / Page.capacity)
                result.page = try loadPage(result.filter)
            } else {
                result.selectable = summary.selectable.count
                try rows("""
                    SELECT owner, reason, checked, COUNT(*), SUM(size) FROM files
                    WHERE checked IS NOT NULL AND \(predicate(filter)) GROUP BY owner, reason, checked
                    """, filter: filter) { stmt in
                    let id = Int(sqlite3_column_int(stmt, 0))
                    guard groups.indices.contains(id),
                          let reason = JunkReason(rawValue: Int(sqlite3_column_int(stmt, 1))) else { throw failure() }
                    let group = groups[id], checked = sqlite3_column_int(stmt, 2) == 1
                    let n = Int(sqlite3_column_int64(stmt, 3)), bytes = sqlite3_column_int64(stmt, 4)
                    result.choice.record(checked: checked, count: n, bytes: bytes, reason: reason)
                    result.categories[group.kind, default: Choice()].record(checked: checked, count: n, bytes: bytes, reason: reason)
                    result.groups[group, default: Choice()].record(checked: checked, count: n, bytes: bytes, reason: reason)
                }
            }
            let size = result.choice.manual ? result.choice.selected : recommended
            if size.count > 0 && !report.activityUnavailable {
                result.selection = Selection(revision: revision, scope: result.filter, automatic: !result.choice.manual,
                                             size: size, review: result.choice.review)
            }
            try Task.checkCancellation()
            return result
        }
    }

    /// Mark the full visible scope, or only an explicit set of visible row IDs.
    /// Restoring recommendations is the sole transition back to NULL.
    func mark(_ value: Bool?, in scope: Filter, ids: [Int64]? = nil) throws {
        try operations.withLock {
            try Task.checkCancellation()
            guard !report.activityUnavailable else { throw CocoaError(.fileWriteNoPermission) }
            var sql = "UPDATE files SET checked = \(value.map { $0 ? "1" : "0" } ?? "NULL") WHERE \(predicate(scope)) AND \(eligible)"
            if let ids {
                guard !ids.isEmpty, ids.count <= Page.capacity else { throw CocoaError(.fileWriteNoPermission) }
                sql += " AND rowid IN (\(ids.map(String.init).joined(separator: ",")))"
            }
            try rows(sql, filter: scope) { _ in }
            revision = UUID()
        }
    }

    /// The confirmation is valid for exactly one version of this scan. Never
    /// mutate the files table under a live SELECT cursor, even on cancellation.
    func remove(_ selection: Selection, progress: @Sendable (Int) -> Void = { _ in },
                running: () -> Set<String>? = JunkPolicy.runningOwners,
                move: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws -> Removal {
        try operations.withLock {
            guard selection.revision == revision, !report.activityUnavailable else {
                throw CocoaError(.fileWriteNoPermission)
            }
            revision = UUID()
            var result = Removal()
            var remaining = report
            var moved = [Int64]()
            var active = running()
            var refreshed = ContinuousClock.now
            var updated = refreshed
            let scope = selection.scope
            let condition = selection.automatic ? "reason = \(JunkReason.stale.rawValue)" : "checked = 1"
            let sql = "SELECT *,rowid FROM files WHERE \(predicate(scope)) AND \(eligible) AND \(condition)"
            var readError: Error?
            do {
                try rows(sql, filter: scope) { stmt in
                    if refreshed.duration(to: .now) > .seconds(1) {
                        active = running()
                        refreshed = .now
                    }
                    let item = try decode(stmt)
                    do {
                        try autoreleasepool { try JunkScanner.trash(item, running: active, move: move) }
                        moved.append(item.rowID)
                        remaining.record(item, count: -1)
                        result.moved += 1
                    } catch { result.skipped += 1 }
                    if updated.duration(to: .now) >= .milliseconds(200) {
                        progress(result.moved + result.skipped)
                        updated = .now
                    }
                }
            } catch { readError = error }
            // A stopped task still owes the UI every successful move. Keep
            // skipped files in place and never discover new files here.
            if !moved.isEmpty {
                for start in stride(from: 0, to: moved.count, by: 512) {
                    let ids = moved[start..<min(start + 512, moved.count)].map(String.init).joined(separator: ",")
                    try execute("DELETE FROM files WHERE rowid IN (\(ids))")
                }
                report = remaining
            }
            if let readError { throw readError }
            result.stopped = Task.isCancelled
            return result
        }
    }
}
