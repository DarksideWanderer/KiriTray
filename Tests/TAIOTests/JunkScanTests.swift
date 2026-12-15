import Foundation
import SQLite3
import SwiftUI
import Testing
@testable import TAIO

struct JunkScanTests {
    private let fm = FileManager.default
    private func folder() throws -> URL {
        let root = fm.temporaryDirectory.appending(path: "TAIO-Junk-Test-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        return root.resolvingSymlinksInPath()
    }

    @discardableResult
    private func file(_ base: URL, _ relative: String, days: Double = 14) throws -> URL {
        let url = base.appending(path: relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 42, count: 4096).write(to: url)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-days * 86_400)], ofItemAtPath: url.path)
        return url
    }

    @Test func largeTransferredIndexCanBeEditedAcrossPages() throws {
        let base = try folder()
        defer { try? fm.removeItem(at: base) }
        try file(base, "Example/seed.cache")
        let scratch = WorkerScratch()
        try scratch.create()
        defer { scratch.clear() }
        let manifest = try makeLargeIndex(base: base, file: scratch.file)
        let index = try JunkIndex.open(scratch.file, manifest: manifest)
        scratch.clear() // FileWorkers releases its transfer directory before the first edit.
        let caches = JunkIndex.Filter(kind: .cache)
        let initial = try index.listing(caches)
        #expect(initial.selection?.size.count == 150_000)
        try index.mark(true, in: caches)
        #expect(try index.listing(.init()).choice.selected.count == 150_000)
        let page = try index.listing(.init(risk: .recommended, page: 1)).page
        #expect(page.checked.count == JunkIndex.Page.capacity)
        let item = try #require(page.items.first)
        try index.mark(false, in: caches, ids: [item.rowID])
        #expect(try index.listing(caches).choice.selected.count == 149_999)
        try index.mark(false, in: caches)
        #expect(try index.listing(caches).selection == nil)
        try index.mark(nil, in: caches)
        #expect(try index.listing(caches).selection?.size == initial.selection?.size)
    }

    @Test func namedIndexStillRejectsSymbolicLinks() throws {
        let base = try folder()
        defer { try? fm.removeItem(at: base) }
        let original = base.appending(path: "index")
        let alias = base.appending(path: "alias")
        let manifest = try JunkIndex.build(plan: .init(roots: []), file: original, running: []).manifest
        try fm.createSymbolicLink(at: alias, withDestinationURL: original)
        #expect(throws: Error.self) { try JunkIndex.open(alias, manifest: manifest) }
    }

    // Grow a real worker database past the page cache without creating
    // thousands of filesystem entries. Only the original seed exists on disk.
    private func makeLargeIndex(base: URL, file: URL) throws -> JunkIndex.Manifest {
        let manifest = try JunkIndex.build(plan: .init(roots: [.init(url: base, kind: .cache)]),
                                           file: file, running: []).manifest
        var db: OpaquePointer?
        defer { sqlite3_close_v2(db) }
        try #require(sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        let sql = """
            WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<149999)
            INSERT INTO files SELECT path || i, root, owner, kind, reason, size, modified,
                nanos, changed, changeNanos, device, inode, logical, NULL
            FROM files, n WHERE files.rowid=1;
            """
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        var report = manifest.report
        let group = try #require(manifest.groups.first)
        let path = base.appending(path: "Example/seed.cache")
        let snapshot = try #require(FileSnapshot(path))
        report.record(JunkCandidate(path: path.path, root: base, group: group, reason: .stale,
                                    snapshot: snapshot), count: 149_999)
        return .init(report: report, groups: manifest.groups, roots: manifest.roots)
    }

    @MainActor @Test func resultsFitInsideTheMainSplitWindow() throws {
        _ = NSApplication.shared
        let base = try folder()
        defer { try? fm.removeItem(at: base) }
        try file(base, "Example/old.cache")
        let index = try JunkIndex.build(plan: .init(roots: [.init(url: base, kind: .cache)]), running: [])
        let results = JunkResults(store: JunkStore(), index: index)
        // A normal-width rendering misses AppKit's zero-width minimum-size probe.
        let detail = NSHostingController(rootView: results)
        #expect(detail.sizeThatFits(in: .zero).height <= 660)

        let split = NavigationSplitView {
            List { Text("Overview") }.listStyle(.sidebar)
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 280)
        } detail: {
            results.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        let host = NSHostingController(rootView: split.frame(minWidth: 980, minHeight: 660))
        let window = NSWindow(contentViewController: host)
        defer { window.orderOut(nil) }
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.setFrame(NSRect(x: 0, y: 0, width: 980, height: 712), display: false)
        host.view.layoutSubtreeIfNeeded()
        #expect(host.view.fittingSize.height <= window.frame.height + 1)
    }

    @Test func discoversOnlyTargetedLocations() throws {
        let base = try folder()
        defer { try? fm.removeItem(at: base) }
        let home = base.appending(path: "Home")
        let include: [String: JunkKind] = [
            "Library/Caches/Example/file": .cache,
            "Library/Caches/Google/Chrome/Default/Cache/data": .browser,
            "Library/Caches/com.apple.Safari/WebKitCache/record": .browser,
            "Library/Logs/Example/output.log": .log,
            "Library/Containers/com.apple.Safari/Data/Library/Caches/Resource/file": .browser,
            "Library/Group Containers/group.app/Library/Logs/test.log": .log,
            "Library/Application Support/Example/Code Cache/cache": .cache,
            "Library/Application Support/Example/Logs/a.log": .log,
            "Library/Application Support/Google/Chrome/Default/Cache/data": .browser,
            "Library/Application Support/Google/Chrome/Profile 3/GPUCache/one": .browser,
            "Library/WebKit/App/WebsiteData/Default/NetworkCache/a": .browser,
            "Library/Developer/Xcode/DerivedData/Sample/Build/a.o": .developer,
            ".npm/_cacache/content-v2/a": .developer,
            ".gradle/caches/modules/a": .developer,
            "Downloads/Tool.DMG": .installer,
            "Downloads/Tool.pkg": .installer,
            ".Trash/old/archive.zip": .trash
        ]
        for path in include.keys { try file(home, path) }
        for path in ["Library/Containers/com.apple.Safari/Data/Documents/contract.pdf",
                     "Library/Application Support/Google/Chrome/Default/Login Data",
                     "Library/Application Support/Google/Chrome/Default/Network/Cookies",
                     "Library/Application Support/Google/Chrome/Default/Local Storage/leveldb/data",
                     "Library/Application Support/Example/Sessions/data",
                     "Library/WebKit/App/WebsiteData/Default/IndexedDB/user",
                     "Library/Developer/Xcode/Archives/App.xcarchive/File",
                     "Downloads/report.pdf", "Downloads/Sub/Other.dmg", "Downloads/file.zip"] {
            try file(home, path)
        }
        let system = base.appending(path: "Shared")
        try file(system, "Logs/system.log")
        let tmp = base.appending(path: "Temp")
        try file(tmp, "a.tmp")
        var locations = JunkLocations(home: home, temporary: tmp, sharedLibrary: system,
                                      containers: true, downloads: true, trash: true)
        let plan = try locations.discover()
        let result = try JunkScanner.scan(roots: plan.roots, installed: { _ in true }, running: [])
        #expect(result.matches == include.count + 2)
        #expect(result.unreadable == 0)
        for (relative, kind) in include {
            let path = home.appending(path: relative).path
            #expect(result.items.first { $0.id == path }?.kind == kind, "\(relative)")
        }
        #expect(result.counts[.temporary] == 1)
        #expect(result.counts[.system] == 1)
        locations.containers = false
        locations.downloads = false
        locations.trash = false
        locations.system = false
        locations.developer = false
        let limited = try JunkScanner.scan(roots: locations.discover().roots, running: [])
        #expect(limited.items.allSatisfy { !$0.path.contains("Containers/") })
        #expect(limited.counts[.installer] == nil && limited.counts[.trash] == nil)
        #expect(limited.counts[.developer] == nil && limited.counts[.system] == nil)
    }

    @Test func recommendationAndProtectionAreIndependentOfVisibility() throws {
        let base = try folder()
        defer { try? fm.removeItem(at: base) }
        for name in ["Idle/old.cache", "Idle/.hidden/token", "Idle/data.db", "Idle/cookies",
                     "Idle/Login Data", "Idle/Local Storage/a", "Idle/Editor.app/Contents/secret",
                     "Active/cached", "com.example.gone/old"] { try file(base, name) }
        try file(base, "Idle/yesterday", days: 3)
        try file(base, "Idle/today", days: 0)
        let roots: [JunkScanner.Root] = [.init(url: base, kind: .cache)]
        let report = try JunkScanner.scan(roots: roots, installed: { _ in false }, running: ["active"])
        #expect(report.matches == 11)
        #expect(report.summary.recommended.count == 1)
        #expect(report.summary.risks[.review]?.count == 2)
        #expect(report.summary.risks[.protected]?.count == 8)
        #expect(report.summary.risks.values.map(\.bytes).reduce(0, +) == report.totalBytes)
        #expect(report.groups.values.map(\.total.count).reduce(0, +) == report.matches)
        #expect(JunkReport.bulkIDs(report.items) == [base.appending(path: "Idle/old.cache").path])
        let blocked = report.items.filter { $0.reason.risk == .protected }
        let denied = JunkScanner.moveToTrash(blocked) { _ in Issue.record("Protected file reached mover") }
        #expect(denied.failed.count == blocked.count)
        let older = try JunkScanner.scan(roots: roots, cutoff: Date().addingTimeInterval(-7 * 86_400))
        #expect(older.matches == 9)
    }

    @Test func packagesAndAliasesCannotWidenCustomScope() throws {
        let base = try folder()
        defer { try? fm.removeItem(at: base) }
        let known = try file(base, "Single/data.log.gz")
        try file(base, "Single/App.app/Contents/hidden.log")
        try file(base, "Single/.secret/hidden.tmp")
        try file(base, "Single/photos.jpg")
        let escaped = try file(base, "Outside/personal.log")
        let root = base.appending(path: "Single")
        try fm.createSymbolicLink(at: root.appending(path: "Alias"), withDestinationURL: escaped.deletingLastPathComponent())
        let report = try JunkScanner.scan(roots: [.init(url: root, kind: nil), .init(url: root, kind: nil)], running: [])
        #expect(report.matches == 1)
        #expect(report.items.first?.path == known.path)
        #expect(report.items.first?.reason.risk == .review)
        let app = base.appending(path: "Library/Application Support/Example")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: app.appending(path: "Cache"), withDestinationURL: escaped.deletingLastPathComponent())
        let plan = try JunkLocations(home: base, temporary: base.appending(path: "Missing"),
                                     sharedLibrary: base.appending(path: "System")).discover()
        #expect(plan.roots.isEmpty)
    }

    @Test func automaticRootsAcceptCaseVariantsButRejectParentLinks() throws {
        let base = try folder()
        defer { try? fm.removeItem(at: base) }
        let cache = try file(base, "Example/cache/block").deletingLastPathComponent()
        let alias = base.appending(path: "Example/Cache")
        let link = base.appending(path: "Link")
        try fm.createSymbolicLink(at: link, withDestinationURL: cache.deletingLastPathComponent())
        var roots: [JunkScanner.Root] = [.init(url: link.appending(path: "cache"), kind: .cache)]
        if FileSnapshot(alias)?.directory == true {
            roots.append(.init(url: alias, kind: .cache))
        }
        roots.append(.init(url: cache, kind: .cache))
        let result = try JunkScanner.scan(roots: roots, running: [])
        #expect(result.unreadable == 1)
        #expect(result.matches == 1)
        #expect(result.items.first?.isCurrent() == true)
        #expect(JunkPolicy.protectedCustomRoot(URL(fileURLWithPath: "/Library/Logs")))
        #expect(JunkPolicy.protectedCustomRoot(URL(fileURLWithPath: "/System/Library/Caches")))
        #expect(JunkPolicy.protectedCustomRoot(base.appending(path: ".Trash/Example")))
    }

    @Test func missingActivityInventoryPreventsRemoval() throws {
        let base = try folder()
        defer { try? fm.removeItem(at: base) }
        try file(base, "Example/old.cache")
        let plan = JunkLocations.Plan(roots: [.init(url: base, kind: .cache)])
        let locked = try JunkIndex.build(plan: plan, running: nil)
        #expect(locked.report.activityUnavailable)
        #expect(locked.report.summary.risks[.protected]?.count == 1)
        #expect(locked.report.summary.recommended.count == 0)
        let index = try JunkIndex.build(plan: plan, running: [])
        let planForTrash = try #require(index.listing(.init(risk: .recommended)).selection)
        let result = try index.remove(planForTrash, running: { nil },
                                      move: { _ in Issue.record("Unverified activity") })
        #expect(result.skipped == 1 && result.moved == 0)
    }

    @Test func paginationAndSearchCoverEveryMatch() throws {
        let base = try folder()
        defer { try? fm.removeItem(at: base) }
        for i in 0..<(JunkIndex.Page.capacity + 3) { try file(base, "Foo/\(i).bin") }
        try file(base, "Bar/文档 100%_Test.log")
        let index = try JunkIndex.build(plan: .init(roots: [.init(url: base, kind: .cache)]), running: [])
        let group = JunkGroup(kind: .cache, owner: "Foo")
        let first = try index.page(.init(group: group))
        let second = try index.page(.init(group: group, page: 1))
        #expect(index.report.items.isEmpty)
        #expect(index.report.matches == JunkIndex.Page.capacity + 4)
        #expect(first.items.count == JunkIndex.Page.capacity && first.hasMore)
        #expect(second.items.count == 3 && !second.hasMore)
        #expect(Set(first.items.map(\.id)).isDisjoint(with: second.items.map(\.id)))
        #expect((first.items + second.items).allSatisfy { $0.isCurrent() })
        let hit = try index.page(.init(query: "100%_test"))
        let choice = try #require(index.listing(.init(group: group, risk: .recommended, page: 1)).selection)
        let allPages = try index.remove(choice,
                                        running: { [] }, move: { url in
            #expect(url.deletingLastPathComponent().lastPathComponent == "Foo")
        })
        #expect(allPages.moved == JunkIndex.Page.capacity + 3)
        #expect(allPages.skipped == 0)
        #expect(try index.listing(.init(risk: .review)).selection == nil)
        #expect(index.report.matches == 1)
        #expect(try index.listing(.init(group: group, page: 1)).filter.page == 0)
        #expect(hit.items.count == 1)
        #expect(hit.items.first?.group.owner == "Bar")
        #expect(try index.page(.init(query: "' OR 1=1 --")).items.isEmpty)
    }

    @Test func bulkUsesFrozenScopeAndRechecksEveryFile() throws {
        let base = try folder()
        defer { try? fm.removeItem(at: base) }
        let expected = try file(base, "Example/old.cache")
        let changed = try file(base, "Example/replaced.cache")
        try file(base, "Example/credentials.db")
        try file(base, "Example/review", days: 2)
        try file(base, "Other/safe")
        let index = try JunkIndex.build(plan: .init(roots: [.init(url: base, kind: .cache)]), running: [])
        try Data("replacement".utf8).write(to: changed, options: .atomic)
        try file(base, "Example/late.cache")
        var selected = JunkIndex.Filter(group: .init(kind: .cache, owner: "Example"), risk: .recommended)
        var called = [URL]()
        let plan = try #require(index.listing(selected).selection)
        let moved = try index.remove(plan, running: { [] }, move: { called.append($0) })
        #expect(called == [expected])
        #expect(moved.moved == 1 && moved.skipped == 1)
        let remaining = try #require(index.listing(selected).selection)
        let busy = try index.remove(remaining, running: { ["example"] }, move: { _ in Issue.record("Started app") })
        #expect(busy.skipped == 1 && busy.moved == 0)
        selected.query = "safe"
        #expect(try index.listing(selected).selection == nil)
        #expect(throws: Error.self) { try index.remove(plan, move: { _ in Issue.record("Stale confirmation") }) }
        #expect(try String(contentsOf: changed, encoding: .utf8) == "replacement")
    }

    @Test func movingSelectedFilesLeavesEverythingElseUntouched() throws {
        let base = try folder()
        defer { try? fm.removeItem(at: base) }
        let cache = base.appending(path: "Caches")
        let destination = base.appending(path: "TestTrash")
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let selected = try file(cache, "Example/chosen")
        let untouched = try file(cache, "Example/keep")
        let protected = try file(cache, "Example/data.sqlite")
        let review = try file(cache, "Example/review", days: 3)
        let plan = JunkLocations.Plan(roots: [.init(url: cache, kind: .cache)])
        let index = try JunkIndex.build(plan: plan, running: [])
        let candidates = try index.page(.init()).items.filter { $0.path != untouched.path }
        try index.mark(true, in: .init(), ids: candidates.map(\.rowID))
        let chosen = try #require(index.listing(.init()).selection)
        #expect(chosen.size.count == 2 && chosen.review == 1)
        let result = try index.remove(chosen, running: { [] }) { url in
            try fm.moveItem(at: url, to: destination.appending(path: url.lastPathComponent))
        }
        #expect(result.moved == 2 && result.skipped == 0)
        #expect(index.report.matches == 2 && index.report.summary.recommended.count == 1)
        for url in [selected, review] {
            #expect(!fm.fileExists(atPath: url.path))
            #expect(fm.fileExists(atPath: destination.appending(path: url.lastPathComponent).path))
        }
        for url in [untouched, protected] { #expect(fm.fileExists(atPath: url.path)) }
        let fresh = try JunkIndex.build(plan: plan, running: [])
        #expect(fresh.report.matches == 2 && fresh.report.summary.recommended.count == 1)
    }

    @Test func cancelStopsAfterCurrentFile() async throws {
        let base = try folder()
        defer { try? fm.removeItem(at: base) }
        for i in 0..<5 { try file(base, "Example/\(i).cache") }
        let index = try JunkIndex.build(plan: .init(roots: [.init(url: base, kind: .cache)]), running: [])
        let choice = try #require(index.listing(.init(risk: .recommended)).selection)
        let result = try await Task.detached {
            try index.remove(choice, running: { [] }, move: { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            })
        }.value
        #expect(result.stopped && result.moved == 1)
        #expect(index.report.matches == 4)
        #expect(try index.page(.init()).items.count == 4)
    }

    @Test func manualNoneIsDifferentFromRecommendationsAndIsScoped() throws {
        let base = try folder()
        defer { try? fm.removeItem(at: base) }
        let cache = base.appending(path: "Cache")
        let other = base.appending(path: "Other")
        let selected = try file(cache, "Example/old.cache")
        let manual = try file(cache, "Example/review", days: 3)
        let locked = try file(cache, "Example/secrets.sqlite")
        let leftover = try file(other, "Example/residual")
        let index = try JunkIndex.build(plan: .init(roots: [
            .init(url: cache, kind: .cache), .init(url: other, kind: .residual)
        ]), running: [])
        let caches = JunkIndex.Filter(kind: .cache)
        let leftovers = JunkIndex.Filter(kind: .residual)
        let group = JunkGroup(kind: .cache, owner: "Example")
        let scoped = JunkIndex.Filter(kind: .cache, group: group)
        let automatic = try #require(index.listing(.init()).selection)
        #expect(automatic.automatic && automatic.size.count == 1)
        try index.mark(true, in: leftovers)
        #expect(try index.listing(caches).selection?.automatic == true)
        try index.mark(true, in: caches)
        let both = try index.listing(.init())
        #expect(both.selection?.size.count == 3 && both.selection?.review == 2)
        #expect(both.categories[.cache]?.selected.count == 2)
        #expect(try index.listing(caches).groups[group]?.selected.count == 2)
        #expect(try index.listing(scoped).page.checked.count == 2)
        try index.mark(false, in: scoped)
        let off = try index.listing(caches)
        #expect(off.choice.manual && off.selection == nil)
        #expect(try index.listing(.init()).selection?.size.count == 1)
        try index.mark(false, in: leftovers)
        #expect(try index.listing(.init()).selection == nil)
        #expect(throws: Error.self) { try index.remove(automatic, move: { _ in Issue.record("Stale plan") }) }
        try index.mark(nil, in: caches)
        #expect(try index.listing(caches).selection?.automatic == true)
        try index.mark(true, in: leftovers)
        try index.mark(true, in: caches)
        let chosen = try #require(index.listing(caches).selection)
        var moved = Set<URL>()
        let result = try index.remove(chosen, running: { [] }, move: { moved.insert($0) })
        #expect(result.moved == 2 && moved == [selected, manual])
        #expect(index.report.matches == 2 && index.report.summary.recommended.count == 0)
        #expect(index.summary(caches).total.bytes == FileSnapshot(locked)?.allocated)
        #expect(try index.listing(caches).selection == nil)
        #expect(try index.listing(leftovers).selection?.size.count == 1)
        #expect(try index.page(.init()).items.map(\.path).sorted() == [locked.path, leftover.path].sorted())
    }

    @Test func searchAndRiskAreHardLimitsForAutomaticAndManualCleanup() throws {
        let base = try folder()
        defer { try? fm.removeItem(at: base) }
        let auto = try file(base, "A/target.cache")
        let review = try file(base, "A/target.review", days: 2)
        let other = try file(base, "B/not-a-match")
        let index = try JunkIndex.build(plan: .init(roots: [.init(url: base, kind: .cache)]), running: [])
        let search = JunkIndex.Filter(kind: .cache, query: "target.")
        let plan = try #require(index.listing(search).selection)
        #expect(plan.automatic && plan.size.count == 1)
        let removed = try index.remove(plan, running: { [] }, move: { #expect($0 == auto) })
        #expect(removed.moved == 1)
        try index.mark(true, in: .init())
        let reviewed = JunkIndex.Filter(kind: .cache, risk: .review, query: "target.")
        let choice = try #require(index.listing(reviewed).selection)
        #expect(!choice.automatic && choice.size.count == 1 && choice.review == 1)
        _ = try index.remove(choice, running: { [] }, move: { #expect($0 == review) })
        #expect(try index.listing(reviewed).selection == nil)
        #expect(try index.page(.init()).items.map(\.path) == [other.path])
        #expect(try index.listing(.init()).selection?.size.count == 1)
    }

    @Test func crossPageSelectionKeepsPositionAndFailedFiles() throws {
        let base = try folder()
        defer { try? fm.removeItem(at: base) }
        for i in 0..<(JunkIndex.Page.capacity + 3) { try file(base, "Example/\(i).log") }
        let index = try JunkIndex.build(plan: .init(roots: [.init(url: base, kind: .cache)]), running: [])
        let group = JunkGroup(kind: .cache, owner: "Example")
        let first = JunkIndex.Filter(kind: .cache, group: group, oldestFirst: true)
        var last = first
        last.page = 1
        let head = try #require(index.page(first).items.first)
        let tail = try #require(index.page(last).items.last)
        try index.mark(true, in: first, ids: [head.rowID])
        try index.mark(true, in: last, ids: [tail.rowID])
        let list = try index.listing(last)
        #expect(list.page.checked == [tail.rowID])
        let choice = try #require(list.selection)
        #expect(choice.size.count == 2)
        let original = index.report.totalBytes
        let result = try index.remove(choice, running: { [] }, move: { url in
            if url == tail.url { throw CocoaError(.fileWriteNoPermission) }
            #expect(url == head.url)
        })
        #expect(result.moved == 1 && result.skipped == 1)
        let updated = try index.listing(last)
        #expect(updated.filter == last && updated.page.items.count == 2)
        #expect(updated.page.checked == [tail.rowID])
        #expect(index.report.totalBytes == original - head.snapshot.allocated)
        #expect(index.summary(last).total.bytes == index.report.totalBytes)
        try index.mark(true, in: last, ids: updated.page.items.map(\.rowID))
        let final = try #require(index.listing(last).selection)
        _ = try index.remove(final, running: { [] }, move: { _ in })
        let clamped = try index.listing(last)
        #expect(clamped.filter == first && clamped.page.items.count == JunkIndex.Page.capacity)
    }
}
