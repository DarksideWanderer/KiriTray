import Foundation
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
        let result = try index.remove(.recommended(.init(risk: .recommended)), running: { nil },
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
        let allPages = try index.remove(.recommended(.init(group: group, risk: .recommended, page: 1)),
                                        running: { [] }, move: { url in
            #expect(url.deletingLastPathComponent().lastPathComponent == "Foo")
        })
        #expect(allPages.moved == JunkIndex.Page.capacity + 3)
        #expect(allPages.skipped == 0)
        #expect(throws: Error.self) {
            try index.remove(.recommended(.init(risk: .review)), move: { _ in Issue.record("Review bulk") })
        }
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
        let moved = try index.remove(.recommended(selected), running: { [] }, move: { called.append($0) })
        #expect(called == [expected])
        #expect(moved.moved == 1 && moved.skipped == 1)
        let busy = try index.remove(.recommended(selected), running: { ["example"] }, move: { _ in Issue.record("Started app") })
        #expect(busy.skipped == 2 && busy.moved == 0)
        selected.query = "safe"
        #expect(throws: Error.self) { try index.remove(.recommended(selected), move: { _ in Issue.record("Search changed") }) }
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
        let result = try index.remove(.individual(candidates), running: { [] }) { url in
            try fm.moveItem(at: url, to: destination.appending(path: url.lastPathComponent))
        }
        #expect(result.moved == 2 && result.skipped == 1)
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
        let result = try await Task.detached {
            try index.remove(.recommended(.init(risk: .recommended)), running: { [] }, move: { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            })
        }.value
        #expect(result.stopped && result.moved == 1)
    }
}
