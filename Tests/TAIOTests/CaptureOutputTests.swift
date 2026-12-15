import AppKit
import Testing
@testable import TAIO

@MainActor
@Suite(.serialized)
struct CaptureOutputTests {
    @Test func keyRoutesThroughSelectionWithoutGlobalEvents() throws {
        _ = NSApplication.shared
        for (code, expected) in [(36, CaptureAction.copy), (76, .copy), (49, .save)] {
            let view = SelectionView(frame: NSRect(x: 0, y: 0, width: 900, height: 640))
            view.primaryHeight = 640
            view.screenFrame = view.bounds
            view.updateSelection()
            var completed: [CaptureAction] = []
            view.finish = { if let result = $0 { completed.append(result.action) } }
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                      timestamp: 0, windowNumber: 0, context: nil,
                                                      characters: "", charactersIgnoringModifiers: "",
                                                      isARepeat: false, keyCode: UInt16(code)))
            view.keyDown(with: event)
            #expect(completed == [expected])
        }
    }

    @Test func screenshotOutputAndPreview() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let ctx = try #require(CGContext(data: nil, width: 48, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let cg = try #require(ctx.makeImage())
        let store = ScreenshotStore(loadPins: false)
        try await store.finish(cg, saving: false, directory: directory, pasteboard: board)
        let data = try #require(board.data(forType: .png))
        #expect(NSBitmapImageRep(data: data)?.pixelsWide == 48)
        #expect(store.image != nil && store.copied && store.latestURL == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        board.clearContents()
        board.setString("preserve", forType: .string)
        let before = board.changeCount
        try await store.finish(cg, saving: true, directory: directory, pasteboard: board)
        let file = try #require(store.latestURL)
        #expect(!store.copied && file.pathExtension == "png")
        #expect(try Data(contentsOf: file) == data)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == [file.lastPathComponent])
        await #expect(throws: Error.self) {
            try await store.finish(cg, saving: true, directory: nil, pasteboard: board)
        }
        #expect(store.image != nil && store.latestURL == nil && !store.copied)
        #expect(board.changeCount == before && board.string(forType: .string) == "preserve")
        store.releasePreview()
        #expect(store.image == nil)
    }

    @Test func brokenBookmarkDoesNotFallBack() throws {
        let suite = "TAIO.Test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data([1, 2, 3]), forKey: "TAIO.capture.longSaveDirectory")
        let location = ScreenshotSaveLocation(defaults: defaults)
        #expect(location.destination == nil)
        try location.setDirectory(nil)
        #expect(location.destination == ScreenshotExport.defaultDirectory)
        #expect(location.errorMessage == nil)
    }
}
