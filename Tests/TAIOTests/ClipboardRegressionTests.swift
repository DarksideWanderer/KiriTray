import AppKit
import Foundation
import Testing
@testable import TAIO

@MainActor
private final class ClipboardFixture {
    let root = FileManager.default.temporaryDirectory.appending(path: "TAIO-Clipboard-\(UUID())")
    let suite = "TAIO.ClipboardTests.\(UUID())"
    let pasteboard = NSPasteboard.withUniqueName()
    let defaults: UserDefaults
    let store: ClipboardStore

    init(seed: [ClipboardItem] = [], automaticPolling: Bool = false) throws {
        defaults = UserDefaults(suiteName: suite)!
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(seed).write(to: root.appending(path: "history.json"))
        store = ClipboardStore(storageURL: root, pasteboard: pasteboard, defaults: defaults,
                               startMonitoring: automaticPolling, registerQuickPanel: false)
        store.excludedBundleIdentifiers = []
    }
    func copy(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        store.poll()
    }
    func copyImage(red: UInt8, jpeg: Bool = false) throws {
        let pixels = Data(Array(repeating: [red, UInt8(0), UInt8(0), UInt8(255)], count: 16).flatMap { $0 })
        let provider = CGDataProvider(data: pixels as CFData)!
        let image = CGImage(width: 4, height: 4, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 16,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: jpeg ? .jpeg : .png, properties: [:]))
        pasteboard.clearContents()
        pasteboard.setData(data, forType: jpeg ? .init("public.jpeg") : .png)
        store.poll()
    }
    func cleanUp() {
        store.flushWrites()
        pasteboard.releaseGlobally()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
}

struct ClipboardRegressionTests {
    @Test @MainActor func quickPanelDistinguishesInsideClicksFromOtherWindows() throws {
        _ = NSApplication.shared
        let frame = NSRect(x: 100, y: 100, width: 420, height: 540)
        let panel = NSPanel(contentRect: frame, styleMask: [.nonactivatingPanel, .titled], backing: .buffered, defer: false)
        let other = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        func mouseDown(in window: NSWindow?, at point: NSPoint, type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                            windowNumber: window?.windowNumber ?? 0, context: nil,
                                            eventNumber: 1, clickCount: 1, pressure: 1))
        }
        for type in [NSEvent.EventType.leftMouseDown, .rightMouseDown, .otherMouseDown] {
            // Even at identical coordinates, a click delivered to a different window is outside.
            let point = NSPoint(x: 150, y: 150)
            let inside = try mouseDown(in: panel, at: point, type: type)
            let outside = try mouseDown(in: other, at: point, type: type)
            #expect(ClipboardQuickPanelController.contains(inside, in: panel))
            #expect(!ClipboardQuickPanelController.contains(outside, in: panel))
            let windowless = try mouseDown(in: nil, at: .zero, type: type)
            #expect(!ClipboardQuickPanelController.contains(windowless, in: panel))
        }
    }

    @Test @MainActor func previewingClipboardImagesDoesNotChangeThePasteboard() async throws {
        let fixture = try ClipboardFixture()
        defer { fixture.cleanUp() }
        try fixture.copyImage(red: 140, jpeg: true)
        fixture.store.flushWrites()
        let item = try #require(fixture.store.items.first)
        let url = try #require(fixture.store.previewURL(for: item))
        fixture.copy("current clipboard")
        let count = fixture.pasteboard.changeCount
        for limit in [160, 292, 1440] {
            let image = await FilePreviewDecoder.shared.read(url, maxPixels: limit, adaptToHeight: true)
            #expect(image != nil)
        }
        #expect(fixture.pasteboard.changeCount == count)
        #expect(fixture.pasteboard.string(forType: .string) == "current clipboard")
        var invalid = item
        invalid.mediaFileName = "../unrelated.png"
        #expect(fixture.store.previewURL(for: invalid) == nil)
        let file = ClipboardItem(id: UUID(), createdAt: Date(), kind: .files, filePaths: [url.path],
                                 mediaFileName: item.mediaFileName, isFavorite: false)
        #expect(fixture.store.previewURL(for: file) == nil)
    }

    @Test @MainActor func editingAPhrasePreservesIdentityAndRejectsEmptyChanges() throws {
        let fixture = try ClipboardFixture()
        defer { fixture.cleanUp() }
        let store = fixture.store
        let key = try #require(store.addPhrase(title: "名片", content: "原文"))
        let original = try #require(store.phrases.first)
        #expect(store.addPhrase(title: "", content: "修改", replacing: key) == nil)
        #expect(store.phrases == [original])
        let edited = store.addPhrase(title: "新标题", content: "新内容", replacing: key)
        #expect(edited == key)
        #expect(store.phrases.count == 1)
        #expect(store.phrases.first?.createdAt == original.createdAt)
        #expect(store.phrases.first?.content == "新内容")
        store.deletePhrase(original)
        #expect(store.addPhrase(title: "名片", content: "过期编辑", replacing: key) == nil)
        #expect(store.phrases.isEmpty)
    }

    @Test @MainActor func indexWritesAreOrderedAndCommittedBeforeQuit() throws {
        let fixture = try ClipboardFixture()
        defer { fixture.cleanUp() }
        for n in 0..<40 { fixture.copy("entry-\(n)") }
        fixture.store.flushWrites()
        let data = try Data(contentsOf: fixture.root.appending(path: "history.json"))
        let items = try JSONDecoder().decode([ClipboardItem].self, from: data)
        #expect(items.map(\.text) == fixture.store.items.map(\.text))
    }

    @Test @MainActor func pausingStopsPollingAndSkipsContentFromThePause() throws {
        let fixture = try ClipboardFixture(automaticPolling: true)
        defer { fixture.cleanUp() }
        #expect(fixture.store.isPolling)
        fixture.copy("before")
        fixture.store.isMonitoring = false
        #expect(!fixture.store.isPolling)
        fixture.copy("private")
        fixture.store.isMonitoring = true
        #expect(fixture.store.isPolling)
        fixture.store.poll()
        #expect(fixture.store.items.map(\.text) == ["before"])
        fixture.copy("after")
        #expect(fixture.store.items.map(\.text) == ["after", "before"])
    }

    @Test @MainActor func distinctImagesAreKeptAndDuplicateDoesNotLeakMedia() throws {
        let fixture = try ClipboardFixture()
        defer { fixture.cleanUp() }
        try fixture.copyImage(red: 40)
        try fixture.copyImage(red: 200)
        fixture.store.flushWrites()
        #expect(fixture.store.items.count == 2)
        #expect(fixture.store.items.allSatisfy { $0.kind == .image })
        try fixture.copyImage(red: 200)
        fixture.store.flushWrites()
        #expect(fixture.store.items.count == 2)
        let media = try FileManager.default.contentsOfDirectory(atPath: fixture.root.appending(path: "Media").path)
        #expect(media.count == 2)
    }

    @Test @MainActor func countLimitPreservesFavoritesAndNewestUnpinnedItems() throws {
        let fixture = try ClipboardFixture()
        defer { fixture.cleanUp() }
        fixture.store.historyLimit = 1
        fixture.copy("favorite")
        fixture.store.toggleFavorite(try #require(fixture.store.items.first))
        fixture.copy("older")
        fixture.copy("newer")
        #expect(fixture.store.items.map(\.text) == ["newer", "favorite"])
        #expect(fixture.store.items.last?.isFavorite == true)
        fixture.store.historyLimit = -1
        #expect(fixture.store.items.map(\.text) == ["favorite"])
    }

    @Test @MainActor func retentionAppliesWhenNewHistoryArrives() throws {
        let old = ClipboardItem(id: UUID(), createdAt: Date().addingTimeInterval(-3 * 86_400), kind: .text, text: "old", isFavorite: false)
        let favorite = ClipboardItem(id: UUID(), createdAt: old.createdAt, kind: .text, text: "favorite", isFavorite: true)
        let fixture = try ClipboardFixture(seed: [old, favorite])
        defer { fixture.cleanUp() }
        fixture.store.retentionDays = 1
        fixture.copy("new")
        #expect(fixture.store.items.map(\.text) == ["new", "favorite"])
    }

    @Test @MainActor func missingImageDoesNotEraseCurrentClipboard() throws {
        let fixture = try ClipboardFixture()
        defer { fixture.cleanUp() }
        fixture.copy("keep me")
        let missing = ClipboardItem(id: UUID(), createdAt: Date(), kind: .image, mediaFileName: "missing.png", isFavorite: false)
        #expect(!fixture.store.restore(missing))
        #expect(fixture.pasteboard.string(forType: .string) == "keep me")
        #expect(fixture.store.errorMessage != nil)
    }

    @Test @MainActor func clearingImageStackReclaimsMedia() throws {
        let fixture = try ClipboardFixture()
        defer { fixture.cleanUp() }
        fixture.store.stackMode = true
        try fixture.copyImage(red: 100)
        fixture.store.flushWrites()
        #expect(fixture.store.stackItems.count == 1)
        fixture.store.clearStack()
        #expect(fixture.store.stackItems.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.root.appending(path: "Media").path).isEmpty)
    }

    @Test @MainActor func webAddressIsNotRestoredAsAFile() throws {
        let fixture = try ClipboardFixture()
        defer { fixture.cleanUp() }
        for text in [false, true] {
            let url = "https://example.invalid/阅读/\(text)?q=1#part"
            let item = NSPasteboardItem()
            item.setString(url, forType: .URL)
            if text { item.setString(url, forType: .string) }
            fixture.pasteboard.clearContents()
            fixture.pasteboard.writeObjects([item])
            fixture.store.poll()
            let stored = try #require(fixture.store.items.first)
            #expect(stored.kind == .text)
            #expect(fixture.store.restore(stored))
            #expect(fixture.pasteboard.string(forType: .string) == url)
        }
        fixture.pasteboard.clearContents()
        fixture.pasteboard.writeObjects([fixture.root as NSURL])
        fixture.store.poll()
        #expect(fixture.store.items.first?.kind == .files)
    }

    @Test @MainActor func jpegOnlyPasteboardIsConvertedOffMainThread() throws {
        let fixture = try ClipboardFixture()
        defer { fixture.cleanUp() }
        try fixture.copyImage(red: 100, jpeg: true)
        fixture.store.flushWrites()
        let first = try #require(fixture.store.items.first)
        #expect(first.kind == .image)
        #expect(first.mediaFileName?.hasSuffix(".png") == true)
    }

    @Test @MainActor func pendingImageKeepsOrderAndRespectsClear() throws {
        let fixture = try ClipboardFixture()
        defer { fixture.cleanUp() }
        try fixture.copyImage(red: 42)
        fixture.copy("after")
        fixture.store.flushWrites()
        #expect(fixture.store.items.map(\.kind) == [.text, .image])
        try fixture.copyImage(red: 43)
        fixture.store.clearNonFavorites()
        fixture.store.stackMode = true
        try fixture.copyImage(red: 44)
        fixture.store.clearStack()
        fixture.store.flushWrites()
        #expect(fixture.store.items.isEmpty && fixture.store.stackItems.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.root.appending(path: "Media").path).isEmpty)
    }

    @Test func olderIndexWithoutContentHashRemainsReadable() throws {
        let json = """
        [{"id":"00000000-0000-0000-0000-000000000001","createdAt":0,"kind":"image","mediaFileName":"old.png","isFavorite":true}]
        """
        let items = try JSONDecoder().decode([ClipboardItem].self, from: Data(json.utf8))
        #expect(items.first?.contentHash == nil)
        #expect(items.first?.isFavorite == true)
    }
}

struct DiskCoverageRegressionTests {
    @Test func includesHiddenDataWithoutFollowingSymbolicLinks() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "TAIO-Disk-\(UUID())")
        try FileManager.default.createDirectory(at: root.appending(path: ".cache"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(repeating: 1, count: 8_192).write(to: root.appending(path: ".cache/data.bin"))
        try FileManager.default.createSymbolicLink(at: root.appending(path: "cycle"), withDestinationURL: root)
        let (node, inaccessible) = try DiskScanner.scanSynchronously(root)
        #expect(inaccessible == 0)
        #expect(node.children.contains { $0.name == ".cache" && $0.logicalSize >= 8_192 })
        #expect(node.children.first { $0.name == "cycle" }?.children.isEmpty == true)
    }
}
