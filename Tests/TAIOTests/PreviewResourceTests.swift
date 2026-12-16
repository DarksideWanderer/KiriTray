import AppKit
import ImageIO
import Testing
@testable import TAIO

@Suite(.serialized)
@MainActor
struct PreviewResourceTests {
    private func frame(width: Int = 6, height: Int = 4) throws -> CGImage {
        let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(NSColor.systemBlue.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(ctx.makeImage())
    }

    @Test func filePreviewBoundsBothAxesWithoutChangingOriginal() async throws {
        let decoder = FilePreviewDecoder()
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: file) }
        for (width, height) in [(1920, 1080), (360, 3840)] {
            let image = try frame(width: width, height: height)
            let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try data.write(to: file)
            let preview = await decoder.read(file, maxPixels: 96)
            let thumbnail = try #require(preview)
            #expect(max(thumbnail.width, thumbnail.height) == 96)
            #expect(abs(Double(thumbnail.width * height - width * thumbnail.height)) <= Double(max(width, height)))
            #expect(try Data(contentsOf: file) == data)
        }
        #expect(await decoder.read(file, maxPixels: 0) == nil)
        try Data([1,2,3]).write(to: file)
        #expect(await decoder.read(file, maxPixels: 96) == nil)
    }

    @Test func longClipboardPreviewsUseTheSamePixelBudgetAsSquareImages() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: file) }
        for (width, height) in [(960, 640), (600, 2400), (72, 3600)] {
            let original = try frame(width: width, height: height)
            let data = try #require(NSBitmapImageRep(cgImage: original).representation(using: .png, properties: [:]))
            try data.write(to: file)
            let result = await FilePreviewDecoder.shared.read(file, maxPixels: 160, adaptToHeight: true)
            let image = try #require(result)
            #expect(image.width * image.height <= 160 * 160 + 640)
            #expect(image.height <= 640)
            if height > width {
                #expect(image.height > 160)
            } else {
                #expect(image.width == 160)
            }
        }
    }

    @Test func windowCacheCoalescesAndHonorsProcessAndPermission() async throws {
        let cg = try frame()
        var reads = 0
        let store = WindowPreviews(lifetime: .milliseconds(150), allowed: { true }) { _,_ in
            reads += 1
            await Task.yield()
            return cg
        }
        let tasks = (0..<12).map { _ in Task { await store.image(windowID: 1, pid: 9) != nil } }
        for task in tasks { #expect(await task.value) }
        #expect(reads == 1)
        #expect(await store.image(windowID: 1, pid: 10) != nil)
        #expect(reads == 2)
        try await Task.sleep(for: .milliseconds(210))
        #expect(store.cachedImage(windowID: 1, pid: 9) == nil)
        #expect(store.cachedImage(windowID: 1, pid: 10) == nil)
    }

    @Test func revokingPermissionDuringCaptureDiscardsFrames() async throws {
        let cg = try frame()
        var granted = true
        let store = WindowPreviews(allowed: { granted }) { number, _ in
            if number == 2 { granted = false }
            return cg
        }
        #expect(await store.image(windowID: 1, pid: 10) != nil)
        #expect(await store.image(windowID: 2, pid: 10) == nil)
        #expect(store.cachedImage(windowID: 2, pid: 10) == nil)
        #expect(store.cachedImage(windowID: 1, pid: 10) == nil)
        #expect(await store.image(windowID: 1, pid: 10) == nil)
        granted = true
        #expect(await store.image(windowID: 1, pid: 10) != nil)
    }

    @Test func suspendedReadersPermitCancellationAndBoundConcurrency() async throws {
        let cg = try frame()
        var started = [CGWindowID]()
        var waiting: [CheckedContinuation<Void, Never>] = []
        var simultaneous = 0
        var maxConcurrent = 0
        let store = WindowPreviews(allowed: { true }) { number, _ in
            started.append(number)
            simultaneous += 1
            maxConcurrent = max(maxConcurrent, simultaneous)
            if started.count <= 2 { await withCheckedContinuation { waiting.append($0) } }
            simultaneous -= 1
            return cg
        }
        let initial = (1...2).map { n in Task { await store.image(windowID: CGWindowID(n), pid: 4) != nil } }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while waiting.count < 2 && ContinuousClock.now < deadline { await Task.yield() }
        try #require(waiting.count == 2)
        var joinedStarted = false
        let joined = Task {
            joinedStarted = true
            return await store.image(windowID: 1, pid: 4) != nil
        }
        let skipped = Task { await store.image(windowID: 3, pid: 4) != nil }
        let next = Task { await store.image(windowID: 4, pid: 4) != nil }
        while !joinedStarted { await Task.yield() }
        initial[0].cancel()
        skipped.cancel()
        #expect(await skipped.value == false)
        #expect(await initial[0].value == false)
        #expect(started.count == 2)
        waiting.forEach { $0.resume() }
        #expect(await initial[1].value)
        #expect(await joined.value)
        #expect(await next.value)
        #expect(maxConcurrent == 2)
        #expect(started.sorted() == [1,2,4])
    }

    private func icon(_ number: CGWindowID) -> ManagedMenuBarItem {
        ManagedMenuBarItem(id: "test", title: "fixture", applicationName: "Fixture",
                           help: nil, originalPosition: .zero, size: .init(width: 20, height: 24),
                           positionSettable: false, ownerPID: 20, windowID: number, element: nil)
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !predicate() && ContinuousClock.now < deadline { await Task.yield() }
        try #require(predicate())
    }

    @Test func iconBurstsRespectIdentityAndNormalRefreshes() async throws {
        let cg = try frame()
        var now = ContinuousClock.now
        var reads = [CGWindowID]()
        let icons = MenuBarIconCapture(directory: nil, captureAllowed: { true }, clock: { now }, directReader: { target in
            reads.append(target.window)
            return MenuBarIconSnapshot(image: cg, logicalSize: target.size)
        })
        let original = icon(1)
        let changed = icon(2)
        icons.update([original, original]) { _ in }
        try await waitUntil { !icons.isCapturing }
        for _ in 0..<20 { icons.update([original]) { _ in } }
        #expect(!icons.isCapturing)
        #expect(reads == [1])
        icons.update([changed]) { _ in }
        try await waitUntil { !icons.isCapturing }
        #expect(reads == [1,2])
        now = now.advanced(by: .seconds(2))
        icons.update([changed]) { _ in }
        try await waitUntil { !icons.isCapturing }
        #expect(reads == [1,2,2])
    }

    @Test func changedTargetsAndReopenedPanelsDoNotLoseTheirFirstRefresh() async throws {
        let cg = try frame()
        for reopen in [false, true] {
            var paused: CheckedContinuation<Void, Never>?
            var reads = [CGWindowID]()
            var publications = [String]()
            let icons = MenuBarIconCapture(directory: nil, captureAllowed: { true }, directReader: { target in
                reads.append(target.window)
                if target.window == 1 { await withCheckedContinuation { paused = $0 } }
                return MenuBarIconSnapshot(image: cg, logicalSize: target.size)
            })
            icons.update([icon(1)]) { if !$0.isEmpty { publications.append("stale") } }
            try await waitUntil { paused != nil }
            if reopen { icons.cancel() }
            icons.update([icon(2)]) { if !$0.isEmpty { publications.append("new") } }
            paused?.resume()
            try await waitUntil { !icons.isCapturing }
            #expect(reads == [1, 2])
            #expect(publications == ["new"])
        }
    }
}
