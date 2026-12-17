import AppKit
import CoreAudio
import Testing
@testable import TAIO

struct BasicToolsTests {
    private func temp() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath()
    }

    private func writeOld(_ name: String, in root: URL, count: Int = 16_384) throws -> URL {
        let url = root.appending(path: name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<count).map { UInt8(truncatingIfNeeded: $0) }).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1000)], ofItemAtPath: url.path)
        return url
    }

    @Test func junkScanSkipsRecentDocumentsAliasesAndHardLinks() throws {
        let root = try temp(), fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let log = try writeOld("旧记录.log", in: root)
        _ = try writeOld("子目录/文件.tmp", in: root)
        _ = try writeOld("保留.pdf", in: root)
        let linked = try writeOld("链接.tmp", in: root)
        try fm.linkItem(at: linked, to: root.appending(path: "副本.tmp"))
        try fm.createSymbolicLink(at: root.appending(path: "别名.log"), withDestinationURL: log)
        try fm.createSymbolicLink(at: root.appending(path: "循环"), withDestinationURL: root)
        try Data("recent".utf8).write(to: root.appending(path: "recent.log"))
        let report = try JunkScanner.scan(roots: [.init(url: root, kind: nil)], cutoff: Date().addingTimeInterval(-86400))
        #expect(Set(report.items.map(\.url.lastPathComponent)) == ["旧记录.log", "文件.tmp"])
        #expect(report.items.allSatisfy { $0.isCurrent() })
        #expect(report.excluded >= 5)
    }

    @Test func junkMoveRechecksIdentityAndKeepsFailures() throws {
        let root = try temp(), fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let first = try writeOld("a.tmp", in: root)
        let second = try writeOld("b.log", in: root)
        _ = try writeOld("c.log", in: root)
        let report = try JunkScanner.scan(roots: [.init(url: root, kind: nil)], cutoff: Date(), running: [])
        try Data("replacement".utf8).write(to: first, options: .atomic)
        var acted: [URL] = []
        let result = JunkScanner.moveToTrash(report.items, running: []) { url in
            if url.standardizedFileURL.path == second.standardizedFileURL.path { throw CocoaError(.fileWriteNoPermission) }
            acted.append(url)
        }
        #expect(acted.map(\.lastPathComponent) == ["c.log"])
        #expect(result.failed.count == 2)
        #expect(result.moved.count == 1)
        #expect(try String(contentsOf: first, encoding: .utf8) == "replacement")
    }

    @Test func junkScanHasBoundAndLabelsMissingAppsAsSuspectedOnly() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try writeOld("com.example.gone/old.cache", in: root)
        _ = try writeOld("com.example.gone/blobs/data", in: root)
        let report = try JunkScanner.scan(roots: [.init(url: root, kind: .cache)], cutoff: Date(), limit: 1, installed: { _ in false })
        #expect(report.truncated)
        #expect(report.items.count == 1)
        #expect(report.items.first?.kind == .residual)
    }

    @Test func duplicateBundleIdentifiersHaveSeparateInstallationsAndSharedFilesStayUnselected() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier":"com.example.sample", "CFBundlePackageType":"APPL"], format: .xml, options: 0)
        for path in ["Sample.app", "Sample 2.app"] {
            let contents = root.appending(path: path + "/Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            try data.write(to: contents.appending(path: "Info.plist"))
        }
        let apps = try ApplicationsStore.discoverApplications(in: [root, root])
        #expect(apps.count == 2)
        #expect(Set(apps.map(\.id)).count == 2)
        let app = try #require(apps.first)
        let bundle = RelatedFile(url: app.url, category: .application, size: 42, confidence: 100)
        let preferences = RelatedFile(url: try writeOld("com.example.sample.plist", in: root), category: .preferences, size: 42, confidence: 100)
        let shared = RelatedFile(url: root, category: .container, size: 45, confidence: 70)
        let files = [bundle, preferences, shared]
        #expect(ApplicationsStore.preselect(files, multipleInstalls: true) == [bundle.id])
        #expect(ApplicationsStore.preselect(files, multipleInstalls: false) == [bundle.id, preferences.id])
    }

    @Test func commandTapRejectsTypingAndHeldModifiers() {
        var gesture = CommandTapGesture()
        func flag(_ value: NSEvent.ModifierFlags, _ time: Double, _ count: UInt32 = 1) -> Bool {
            gesture.receive(value, at: time, keyCount: count)
        }
        #expect(!flag(.command, 0))
        #expect(!flag([], 0.1, 2))
        #expect(!flag(.command, 0.19, 2))
        #expect(!flag([], 0.23, 2))
        #expect(!flag(.command, 0.3, 2))
        #expect(flag([], 0.4, 2))
        #expect(!flag(.command, 0.5))
        #expect(!flag([.command, .shift], 0.54))
        #expect(!flag([], 0.6))
        #expect(!flag(.command, 0.7))
        #expect(!flag([], 1.4))
    }

    @Test func shortcutParserPreservesNamedKeys() {
        #expect(KeyboardShortcutSimulator.parse("⌘ Space")?.1 == 49)
        #expect(KeyboardShortcutSimulator.parse("⌥⌘Esc")?.1 == 53)
        #expect(KeyboardShortcutSimulator.parse("⌃⌥V")?.1 == 9)
        #expect(KeyboardShortcutSimulator.parse("⌘unknown") == nil)
    }

    @Test func delayedPasteRequiresSameTargetAndSameContents() {
        #expect(ClipboardStore.canPaste(target: 100, frontmost: 100, expectedCount: 3, currentCount: 3))
        #expect(!ClipboardStore.canPaste(target: 100, frontmost: 101, expectedCount: 3, currentCount: 3))
        #expect(!ClipboardStore.canPaste(target: 100, frontmost: 100, expectedCount: 3, currentCount: 4))
        #expect(!ClipboardStore.canPaste(target: getpid(), frontmost: getpid(), expectedCount: 3, currentCount: 3))
    }

    @Test func archiveCollisionPreservesAllOriginalsAndKeepsExtractedTreeTogether() async throws {
        let root = try temp()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let input = root.appending(path: "input")
        _ = try writeOld("a.txt", in: input)
        _ = try writeOld("b.txt", in: input)
        let archive = root.appending(path: "sample.zip")
        try await ArchiveEngine.run("/usr/bin/zip", arguments: ["-q", archive.path, "a.txt", "b.txt"], directory: input)
        try Data("existing".utf8).write(to: root.appending(path: "a.txt"))
        try fm.createDirectory(at: root.appending(path: "sample"), withIntermediateDirectories: false)
        let result = try await ArchiveEngine.extract(archive, to: root, intoFolder: true)
        #expect(result.lastPathComponent == "sample 2")
        #expect(try String(contentsOf: root.appending(path: "a.txt"), encoding: .utf8) == "existing")
        #expect(!fm.fileExists(atPath: root.appending(path: "b.txt").path))
        for file in ["a.txt", "b.txt"] {
            let restored = try Data(contentsOf: root.appending(path: "sample 2/" + file))
            #expect(try Data(contentsOf: input.appending(path: file)) == restored)
        }
        #expect(try !fm.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".TAIO-Archive-") })
    }

    @Test func stereoGainScalesBothChannelsAndRestoresWithoutClipping() {
        let control = MixerGain()
        func render(_ gain: Float) -> [Float] {
            var input: [Float] = [1, -1, 0.5, -0.25]
            var output = Array(repeating: Float(0), count: 4)
            control.set(gain)
            input.withUnsafeMutableBytes { source in
                output.withUnsafeMutableBytes { sink in
                    var src = AudioBufferList(mNumberBuffers: 1, mBuffers: .init(mNumberChannels: 2, mDataByteSize: 16, mData: source.baseAddress))
                    var dst = AudioBufferList(mNumberBuffers: 1, mBuffers: .init(mNumberChannels: 2, mDataByteSize: 16, mData: sink.baseAddress))
                    control.render(&src, &dst)
                }
            }
            return output
        }
        #expect(render(0.5) == [0.5, -0.5, 0.25, -0.125])
        #expect(render(0) == [0, 0, 0, 0])
        #expect(render(2) == [1, -1, 0.5, -0.25])
        #expect(control.renderCount == 3)
        #expect(!control.failed)
    }

    @Test func muteRetainsLastLevelInEachSession() {
        let process = SoundProcess(id: 42, pid: 17, name: "Player", running: true)
        let device = SoundDevice(id: 1, uid: "out", name: "Output", roles: [.output])
        var mix = AppMix(process: process, route: .playback(device), level: 0.34, muted: true)
        #expect(mix.gain == 0)
        mix.muted = false
        #expect(mix.gain == 0.34)
        #expect(SoundRole.input.scope != SoundRole.output.scope)
        #expect(SoundRole.alerts.selector != SoundRole.output.selector)
    }
    @Test func diskCountsBlocksOnceAndKeepsKnownZero() throws {
        let root = try temp(), fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let a = try writeOld("a", in: root, count: 131_072)
        let single = try DiskScanner.scanSynchronously(root).0
        try fm.linkItem(at: a, to: root.appending(path: "b"))
        let sparse = root.appending(path: "sparse")
        try Data().write(to: sparse)
        let handle = try FileHandle(forWritingTo: sparse)
        try handle.truncate(atOffset: 256 * 1024 * 1024)
        try handle.close()
        let result = try DiskScanner.scanSynchronously(root).0
        #expect(result.children.count == 3)
        #expect(result.children.filter(\.sharedLink).count == 2)
        let node = try #require(result.children.first { $0.name == "sparse" })
        #expect(node.logicalSize == 256 * 1024 * 1024)
        #expect(node.size == FileSnapshot(sparse)?.allocated)
        #expect(result.size == single.size + node.size)
    }

    @Test func diskTrashRechecksFileAndParentTreeBeforeAnyMove() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = try writeOld("nested/a", in: root)
        let result = try DiskScanner.scanSynchronously(root).0
        let node = try #require(result.children.first?.children.first)
        var moves = [URL]()
        try node.trashIfUnchanged { moves.append($0) }
        #expect(moves.map { $0.standardizedFileURL.path } == [file.standardizedFileURL.path])
        try Data("replacement".utf8).write(to: file, options: .atomic)
        #expect(throws: Error.self) { try node.trashIfUnchanged { moves.append($0) } }
        #expect(throws: Error.self) { try result.trashIfUnchanged { moves.append($0) } }
        #expect(moves.count == 1)
        #expect(try String(contentsOf: file, encoding: .utf8) == "replacement")
    }

    @Test func largestJunkEntriesIncludeLaterRoots() throws {
        let first = try temp(), second = try temp()
        defer { for url in [first, second] { try? FileManager.default.removeItem(at: url) } }
        for i in 1...4 { _ = try writeOld("\(i).log", in: first, count: i * 16384) }
        let big = try writeOld("large.log", in: second, count: 131072)
        let roots = [first, second].map { JunkScanner.Root(url: $0, kind: .log) }
        let report = try JunkScanner.scan(roots: roots, cutoff: Date(), limit: 2)
        #expect(report.items.count == 2 && report.matches == 5 && report.truncated)
        #expect(report.items.first?.url.path == big.path)
        #expect(report.items.last?.url.lastPathComponent == "4.log")
    }

    @Test(arguments: [false, true]) func safeRelativeLinksRoundTrip(tar: Bool) async throws {
        let root = try temp(), fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let folder = root.appending(path: "Package")
        let source = try writeOld("v1.txt", in: folder)
        try fm.createSymbolicLink(atPath: folder.appending(path: "current").path, withDestinationPath: "v1.txt")
        let archive = root.appending(path: tar ? "sample.tar.gz" : "sample.zip")
        _ = try await FinderArchive.create(items: [folder], destination: archive, tarGzip: tar)
        let result = try await ArchiveEngine.extract(archive, to: root.appending(path: "unpacked"))
        let link = result.appending(path: "Package/current")
        #expect(try fm.destinationOfSymbolicLink(atPath: link.path) == "v1.txt")
        #expect(try Data(contentsOf: link) == Data(contentsOf: source))
    }

    @Test(arguments: ["/tmp", "../../outside", "absent", "current"]) func invalidLinksNeverPublished(target: String) async throws {
        let root = try temp(), fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let folder = root.appending(path: "Package")
        _ = try writeOld("file.txt", in: folder)
        try fm.createSymbolicLink(atPath: folder.appending(path: "current").path, withDestinationPath: target)
        let archive = root.appending(path: "sample.tar.gz")
        try await ArchiveEngine.run("/usr/bin/tar", arguments: ["-czf", archive.path, "-C", root.path, "Package"])
        let result = root.appending(path: "unpacked")
        await #expect(throws: Error.self) { try await ArchiveEngine.extract(archive, to: result) }
        #expect(!fm.fileExists(atPath: result.path))
    }

    @Test func failedGIFExportKeepsOriginalAndRejectsReplacements() async throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try writeOld("sample.mov", in: root)
        let original = try #require(FileSnapshot(source))
        await #expect(throws: Error.self) { try await CaptureCoordinator.convertToGIF(source, original: original) }
        #expect(FileSnapshot(source) == original)
        let replacement = Data("new".utf8)
        try replacement.write(to: source, options: .atomic)
        await #expect(throws: Error.self) { try await CaptureCoordinator.convertToGIF(source, original: original) }
        #expect(try Data(contentsOf: source) == replacement)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "sample.gif").path))
    }

    @Test func permissionPlanExcludesOptionalAndUnknownAccess() throws {
        #expect(!PermissionStatus.unknown.requiresAction)
        #expect(!PermissionStatus.unavailable.requiresAction)
        #expect(!PermissionStatus.granted.requiresAction)
        #expect(PermissionStatus.denied.requiresAction)
        let suite = "TAIO.perms.test." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for key in ["TAIO.iBar.monitorEnabled", "TAIO.iDock.hoverEnabled", "TAIO.iTab.enabled", "TAIO.FlyKey.enabled", "clipboard.autoPaste"] {
            defaults.set(false, forKey: key)
        }
        #expect(PermissionCenter.guidedIDs(defaults: defaults).isEmpty)
        defaults.set(true, forKey: "TAIO.iTab.enabled")
        #expect(PermissionCenter.guidedIDs(defaults: defaults) == [.accessibility, .screenRecording])
        defaults.set(false, forKey: "TAIO.iTab.previews")
        #expect(PermissionCenter.guidedIDs(defaults: defaults) == [.accessibility])
        #expect(!PermissionID.allCases.contains { $0.rawValue == "camera" })
    }

    @Test func concurrentArchiveProcessesDoNotBlockWaitingForDiagnostics() async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<12 {
                group.addTask { try await ArchiveEngine.run("/usr/bin/true", arguments: []) }
            }
            try await group.waitForAll()
        }
    }

}
