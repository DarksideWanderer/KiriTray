import AppKit
import Foundation
import Testing
@testable import TAIO

@Suite(.serialized)
struct WorkflowReadinessTests {
    private func temporary() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    @Test func specialKeysDecodeWithoutPrivateGlyphs() {
        func key(_ char: String?, _ code: Int? = nil, _ glyph: Int? = nil) -> String? {
            FlyKeyName.shortcut(character: char, virtual: code, glyph: glyph, modifiers: 3)
        }
        #expect(key("\u{f700}") == "⌥⇧⌘↑")
        #expect(key("\u{f703}") == "⌥⇧⌘→")
        #expect(key("\u{7f}") == "⌥⇧⌘⌫")
        #expect(key("\r") == "⌥⇧⌘↩")
        #expect(key("\t") == "⌥⇧⌘⇥")
        #expect(key("\u{f70f}") == "⌥⇧⌘F12")
        #expect(key("\u{f8ff}", 124) == "⌥⇧⌘→")
        #expect(key("\u{fffd}", nil, 98) == "⌥⇧⌘PgUp")
        #expect(key(nil, nil, 107) == "⌥⇧⌘PgDn")
        #expect(key(nil, 0) == "⌥⇧⌘A")
        #expect(key("", 96) == "⌥⇧⌘F5")
        #expect(key("\u{f8ff}") == nil)
        #expect(FlyKeyName.shortcut(character: "i", virtual: nil, glyph: nil, modifiers: 12) == "⌃I")
    }

    @Test @MainActor func appCommandSearchMatchesWordsAndModifierAliases() {
        let item = ShortcutEntry(id: "sample", group: "窗口", title: "最大化", shortcut: "⌃⌥⌘F", element: nil)
        #expect(FlyKeyColumns.matches(item, query: "窗口 最大"))
        #expect(FlyKeyColumns.matches(item, query: "cmd+ctrl+option+f"))
        #expect(!FlyKeyColumns.matches(item, query: "cmd+shift+f"))
    }

    @Test @MainActor func everySystemShortcutCanBeParsed() {
        let entries = FlyKeyController.systemShortcuts
        #expect(Set(entries.map(\.id)).count == entries.count)
        for entry in entries { #expect(KeyboardShortcutSimulator.parse(entry.shortcut) != nil) }
        for (idx, key) in FlyKeyName.functions.enumerated() {
            #expect(KeyboardShortcutSimulator.parse("⌥F\(idx + 1)")?.1 == CGKeyCode(key))
        }
    }

    @Test @MainActor func recordingUsesEvenPixelsWithoutUpscalingAndStaysOnScreen() {
        #expect(RecordingResolution.fullHD.pixels(CGSize(width: 3840, height: 2160)) == CGSize(width: 1920, height: 1080))
        #expect(RecordingResolution.hd.pixels(CGSize(width: 2160, height: 3840)) == CGSize(width: 720, height: 1280))
        #expect(RecordingResolution.hd.pixels(CGSize(width: 321, height: 271)) == CGSize(width: 320, height: 270))
        #expect(RecordingResolution.fullHD.pixels(CGSize(width: 2560, height: 1600)) == CGSize(width: 1728, height: 1080))
        let screen = CGRect(x: 0, y: 0, width: 1280, height: 720)
        for box in [screen, CGRect(x: 10,y: 20,width: 60,height: 40), CGRect(x: 1050,y: 610,width: 200,height: 100)] {
            let panel = RecordingSelectionBar.placement(size: CGSize(width: 552, height: 220), in: screen, target: box)
            #expect(screen.contains(panel))
            if box != screen { #expect(!box.intersects(panel)) }
        }
    }

    @Test @MainActor func timedRecordingCannotStopTheNextSession() async throws {
        let schedule = RecordingStopSchedule()
        var stopped: [String] = []
        schedule.arm(seconds: 1) { stopped.append("cancelled") }
        schedule.cancel()
        schedule.arm(seconds: 0) { stopped.append("manual") }
        schedule.arm(seconds: 1) { stopped.append("replaced") }
        schedule.arm(seconds: 1) { stopped.append("current") }
        try await Task.sleep(for: .milliseconds(1350))
        #expect(stopped == ["current"])
    }

    @Test func junkTotalsIncludeTruncatedEntriesButNotDocumentsOrRecentFiles() throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["data.log.1", "data.log.gz", "photo.gz", "new.log", "data.log.doc", "tiny.tmp"] {
            let url = root.appending(path: name)
            try Data(repeating: 34, count: name == "tiny.tmp" ? 80 : 32768).write(to: url)
            if name != "new.log" { try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: url.path) }
        }
        let roots = [JunkScanner.Root(url: root, kind: nil)]
        let result = try JunkScanner.scan(roots: roots, cutoff: Date().addingTimeInterval(-86_400), limit: 1,
                                          minimumBytes: 16_384, kinds: [.log, .temporary])
        #expect(result.matches == 2)
        #expect(result.items.count == 1)
        #expect(result.counts[.log] == 2)
        #expect(result.totalBytes >= 65536)
        #expect(result.truncated)
        let log = try JunkScanner.scan(roots: roots, cutoff: Date().addingTimeInterval(-86_400), kinds: [.log])
        #expect(Set(log.items.map(\.url.lastPathComponent)) == ["data.log.gz","data.log.1"])
    }

    @Test func suspectedResidueRequiresIndividualReview() throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["com.test.unknown", "com.test.installed"] {
            let folder = root.appending(path: name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let entry = folder.appending(path: "entry")
            try Data(repeating: 31, count: 16384).write(to: entry)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: entry.path)
        }
        var result = try JunkScanner.scan(roots: [.init(url: root, kind: .cache)], cutoff: Date().addingTimeInterval(10),
                                          installed: { $0 == "com.test.installed" }, running: [])
        #expect(result.matches == 2)
        let safe = JunkReport.bulkIDs(result.items)
        #expect(safe.count == 1)
        #expect(safe.first?.contains("com.test.installed") == true)
        result.removeMoved(safe)
        #expect(result.matches == 1)
        #expect(result.totalBytes == result.items.first?.snapshot.allocated)
        #expect(result.items.first?.kind == .residual)
    }

    @Test(arguments: [ArchiveFormat.zip, .sevenZip, .tarGzip])
    func batchArchivesRoundTripWithUnicodeAndCollisionProtection(_ format: ArchiveFormat) async throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "数据 A.txt")
        let second = root.appending(path: "-文件 2.txt")
        let data = Data("中文及空格".utf8)
        try data.write(to: file)
        try Data("second".utf8).write(to: second)
        let archive = root.appending(path: "output." + format.fileExtension)
        _ = try await FinderArchive.create(items: [file,second], destination: archive, format: format, level: 6)
        let output = try await ArchiveEngine.extract(archive, to: root.appending(path: "results"))
        #expect(try Data(contentsOf: output.appending(path: file.lastPathComponent)) == data)
        #expect(try String(contentsOf: output.appending(path: second.lastPathComponent), encoding: .utf8) == "second")
        await #expect(throws: (any Error).self) {
            _ = try await FinderArchive.create(items: [file, second], destination: archive, format: format, level: 6)
        }
    }

    @MainActor private func waitForJobs(_ store: ArchiveStore) async throws {
        let until = ContinuousClock.now.advanced(by: .seconds(25))
        while store.jobs.contains(where: { $0.state == .running }) && ContinuousClock.now < until {
            try await Task.sleep(for: .milliseconds(30))
        }
        try #require(store.jobs.allSatisfy { $0.state == .succeeded }, "\(store.jobs.map(\.state))")
    }

    @MainActor @Test func sevenZipSingleFolderAndSeparateBatchOutputs() async throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ArchiveStore()
        let src = root.appending(path: "input")
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: false)
        let file = src.appending(path: "sample.txt")
        try Data("test".utf8).write(to: file)
        let dest = root.appending(path: "demo.7z")
        store.compress(source: src, destination: dest, format: .sevenZip, keepParentFolder: false)
        try await waitForJobs(store)
        store.extract(source: dest, destination: root, separate: true)
        store.extract(source: dest, destination: root, separate: true)
        try await waitForJobs(store)
        for name in ["demo", "demo 2"] {
            #expect(try String(contentsOf: root.appending(path: name + "/sample.txt"), encoding: .utf8) == "test")
        }
        store.clearFinished()
        #expect(store.jobs.isEmpty)
    }
}
