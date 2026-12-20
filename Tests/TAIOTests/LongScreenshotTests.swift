import AppKit
import ImageIO
import Testing
@testable import TAIO

@Suite(.serialized)
struct LongScreenshotTests {
    @Test func automaticWheelUsesSelectionAndRejectsUnknownWindows() throws {
        let point = CGPoint(x: -80, y: 120)
        let bounds = CGRect(x: -500, y: 0, width: 500, height: 650)
        let source = LongCaptureSource(pid: 42, windowID: 81, bounds: bounds)
        let wheel = try #require(LongCaptureWheel.event(for: source, point: point, step: 25))
        #expect(wheel.location == point)
        #expect(wheel.flags.isEmpty)
        #expect(wheel.getIntegerValueField(.eventTargetUnixProcessID) == 42)
        #expect(wheel.getIntegerValueField(.eventSourceUserData) == LongCaptureWheel.marker)
        #expect(wheel.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -25)
        #expect(LongScrollFeedback(height: 2).step == 4)
        #expect(LongScrollFeedback(height: 4000).step == 32)
        #expect(LongCaptureWheel.event(for: source, point: .zero, step: 25) == nil)
        #expect(LongCaptureWheel.event(for: .init(pid: 42, windowID: nil, bounds: bounds), point: point, step: 25) == nil)
    }

    @Test func feedbackTracksAppSpeedAndScale() {
        var speed = LongScrollFeedback(height: 500)
        #expect(speed.step == 25)
        speed.moved(pixels: 400, viewport: 1000)
        #expect(speed.step == 12)
        for _ in 0..<12 { speed.moved(pixels: Int(speed.step), viewport: 1000) }
        #expect(speed.step == 175)
        speed.moved(pixels: 665, viewport: 1000)
        #expect(speed.step == 50)
        let first = speed.stationary()
        speed.moved(pixels: 30, viewport: 1000)
        let second = speed.stationary(), third = speed.stationary()
        #expect(!first && !second && third)
    }

    @Test func renderedChromeMathPageWithVariableDisplacements() throws {
        let url = try #require(Bundle.module.url(forResource: "chrome-math", withExtension: "png",
                                                 subdirectory: "Fixtures/LongScreenshot"))
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let page = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(page.width == 766 && page.height == 5130)
        // Sample the table, underbraces, aligned equations and sparse regions
        // from the rendered document, with its actual fixed header and footer.
        let start = 3470
        func viewport(_ offset: Int, contentHeight: Int = 418) throws -> CGImage {
            let height = contentHeight + 70
            let ctx = try #require(CGContext(data: nil, width: 766, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            for (top, dest, count) in [(0, height-38, 38), (start+offset, 32, contentHeight), (page.height-32, 0, 32)] {
                let crop = try #require(page.cropping(to: CGRect(x: 0, y: top, width: 766, height: count)))
                ctx.draw(crop, in: CGRect(x: 0, y: dest, width: 766, height: count))
            }
            return try #require(ctx.makeImage())
        }
        var result = try LongScreenshotAccumulator(first: viewport(0))
        for offset in [24, 85, 166, 356, 405, 477, 486, 658, 772, 900] {
            let update = result.append(try viewport(offset))
            #expect(update == .appended)
            #expect(result.height == 488 + offset)
        }
        let actual = try #require(LongScreenshotPixels(cgImage: result.render()))
        let expected = try #require(LongScreenshotPixels(cgImage: viewport(0, contentHeight: 1318)))
        let identical = actual.bytes == expected.bytes
        #expect(identical)
    }

    @Test func actualScreenCaptureFramesMatchAtNormalAutoRollStep() throws {
        func read(_ name: String) throws -> CGImage {
            let url = try #require(Bundle.module.url(forResource: name, withExtension: "png", subdirectory: "Fixtures/LongScreenshot"))
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        }
        let first = try read("at-zero-125-pair"), next = try read("at-125")
        #expect(LongScreenshotStitcher.overlap(bottom: first, top: next) == 235)
        var buffer = try LongScreenshotAccumulator(first: first)
        #expect(buffer.append(next) == .appended)
        #expect(buffer.height == 485)
    }
    @Test func actualScreenCaptureFramesMatchDespiteSmallFixedOverlay() throws {
        func read(_ name: String) throws -> CGImage {
            let url = try #require(Bundle.module.url(forResource: name, withExtension: "png", subdirectory: "Fixtures/LongScreenshot"))
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        }
        let first = try read("at-zero"), next = try read("at-25")
        #expect(LongScreenshotStitcher.overlap(bottom: first, top: next) == 335)
        var buffer = try LongScreenshotAccumulator(first: first)
        #expect(buffer.append(next) == .appended)
        #expect(buffer.height == 385)
    }
    @Test func sourceGuardRejectsOtherApplicationsAndWindows() {
        let source = LongCaptureSource(pid: 10, windowID: 20)
        #expect(source.matches(.init(pid: 10, windowID: 20)))
        #expect(!source.matches(.init(pid: 10, windowID: 21)))
        #expect(!source.matches(.init(pid: 11, windowID: 20)))
        #expect(!source.matches(.init(pid: 10, windowID: nil)))
    }
    func image(start: Int, height: Int) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 240, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        // Similar adjacent bands expose false matches from a loose first-match threshold.
        for row in 0..<height {
            let index = start + row
            context.setFillColor(CGColor(red: CGFloat(index / 50 % 17) / 17, green: 0.6, blue: 0.75, alpha: 1))
            context.fill(CGRect(x: 0, y: height - row - 1, width: 240, height: 1))
            context.setFillColor(CGColor(gray: CGFloat(index % 23) / 23, alpha: 1))
            context.fill(CGRect(x: 20, y: height - row - 1, width: 150, height: 1))
        }
        return try #require(context.makeImage())
    }
    @Test @MainActor func selectsPreciseOverlapInsteadOfSimilarAdjacentRows() throws {
        let first = try image(start: 0, height: 448)
        let next = try image(start: 280, height: 448)
        let overlap = try #require(LongScreenshotStitcher.overlap(bottom: first, top: next))
        #expect(overlap == 168)
        let result = try #require(LongScreenshotStitcher.stitch(top: first, bottom: next, overlap: overlap))
        #expect(result.height == 728)
    }

    @Test func accumulatesManyViewportsWithoutMatchingAgainstWholeImage() throws {
        let first = try image(start: 0, height: 448)
        var buffer = try LongScreenshotAccumulator(first: first)
        for index in 1...14 { #expect(buffer.append(try image(start: index * 280, height: 448)) == .appended) }
        #expect(buffer.height == 448 + 14 * 280)
        #expect(buffer.frameCount == 15)
        let result = try #require(LongScreenshotPixels(cgImage: buffer.render()))
        let expected = try #require(LongScreenshotPixels(cgImage: image(start: 0, height: buffer.height)))
        #expect(result.bytes == expected.bytes)
    }

    @Test func slowScrollingSupportsLargeOverlap() throws {
        var buffer = try LongScreenshotAccumulator(first: image(start: 0, height: 448))
        #expect(buffer.append(try image(start: 30, height: 448)) == .appended)
        #expect(buffer.height == 478)
    }

    @Test func stationaryBottomDoesNotAppendDuplicateRows() throws {
        let first = try image(start: 0, height: 448)
        var buffer = try LongScreenshotAccumulator(first: first)
        for _ in 0..<5 { #expect(buffer.append(first) == .unchanged) }
        #expect(buffer.height == 448)
        #expect(buffer.frameCount == 1)
    }

    @Test func unrelatedFrameDoesNotCorruptExistingResult() throws {
        var buffer = try LongScreenshotAccumulator(first: image(start: 0, height: 448))
        #expect(buffer.append(try image(start: 8_000, height: 448)) == .mismatch)
        #expect(buffer.height == 448)
        #expect(buffer.append(try image(start: 280, height: 448)) == .appended)
    }

    @Test func outputLimitRetainsPreviouslyAcceptedRows() throws {
        var buffer = try LongScreenshotAccumulator(first: image(start: 0, height: 448), maximumHeight: 800)
        #expect(buffer.append(try image(start: 280, height: 448)) == .appended)
        #expect(buffer.append(try image(start: 560, height: 448)) == .limit)
        #expect(buffer.height == 728)
        #expect(try buffer.render().height == 728)
    }

    @Test func changedDimensionsAreRejected() throws {
        var buffer = try LongScreenshotAccumulator(first: image(start: 0, height: 448))
        #expect(buffer.append(try image(start: 280, height: 500)) == .mismatch)
        #expect(buffer.height == 448)
    }

    @Test func completionKeysHaveExplicitMeaningAndIgnoreRepeats() {
        #expect(ScreenshotKeyAction.action(keyCode: 36, repeating: false, modifiers: []) == .copy)
        #expect(ScreenshotKeyAction.action(keyCode: 76, repeating: false, modifiers: []) == .copy)
        #expect(ScreenshotKeyAction.action(keyCode: 49, repeating: false, modifiers: []) == .save)
        #expect(ScreenshotKeyAction.action(keyCode: 53, repeating: false, modifiers: []) == .cancel)
        #expect(ScreenshotKeyAction.action(keyCode: 49, repeating: true, modifiers: []) == nil)
        #expect(ScreenshotKeyAction.action(keyCode: 36, repeating: false, modifiers: [.command]) == nil)
    }

    @Test func unsetDirectoryDoesNotWriteAnything() throws {
        #expect(throws: (any Error).self) { try ScreenshotExport.save(Data([1, 2]), directory: nil) }
    }

    @Test func exportUsesChosenDirectoryAndCannotOverwriteExistingFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let data = Data([1, 2, 3])
        let url = try ScreenshotExport.save(data, directory: folder, filename: "capture.png")
        #expect(try Data(contentsOf: url) == data)
        #expect(throws: (any Error).self) { try ScreenshotExport.save(Data([4]), directory: folder, filename: "capture.png") }
        #expect(try Data(contentsOf: url) == data)
        #expect(throws: (any Error).self) { try ScreenshotExport.save(data, directory: folder, filename: "../escape.png") }
    }

    @Test @MainActor func directoryBookmarkPersistsAndCanBeCleared() throws {
        let suite = "TAIO.LongScreenshotTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let location = ScreenshotSaveLocation(defaults: defaults)
        #expect(location.directory == nil)
        try location.setDirectory(FileManager.default.temporaryDirectory)
        #expect(ScreenshotSaveLocation(defaults: defaults).directory?.standardizedFileURL == FileManager.default.temporaryDirectory.standardizedFileURL)
        try location.setDirectory(nil)
        #expect(ScreenshotSaveLocation(defaults: defaults).directory == nil)
    }

    @Test @MainActor func inMemoryAcceptanceDoesNotInventSavedURL() throws {
        let store = ScreenshotStore()
        store.acceptInMemory(try image(start: 0, height: 448))
        #expect(store.image != nil)
        #expect(store.latestURL == nil)
        let revision = store.imageRevision
        store.releasePreview()
        store.resetShell()
        #expect(store.image == nil && store.latestURL == nil)
        #expect(store.imageRevision != revision)
    }

    private func framed(_ offset: Int, contentHeight: Int = 320, top: Int = 86, bottom: Int = 64) throws -> CGImage {
        let height = top + contentHeight + bottom
        let context = try #require(CGContext(data: nil, width: 240, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0.15, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 240, height: height))
        context.setFillColor(CGColor(gray: 0.85, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 240, height: bottom))
        context.draw(try image(start: offset, height: contentHeight), in: CGRect(x: 0, y: bottom, width: 240, height: contentHeight))
        return try #require(context.makeImage())
    }

    @Test func topAndBottomBarsAppearExactlyOnceWithVariableSteps() throws {
        for (header, footer) in [(86, 64), (0, 95), (160, 0), (220, 168)] {
            var buffer = try LongScreenshotAccumulator(first: framed(0, top: header, bottom: footer))
            for offset in [36, 164, 199, 369, 376] {
                #expect(buffer.append(try framed(offset, top: header, bottom: footer)) == .appended)
            }
            #expect(buffer.append(try framed(376, top: header, bottom: footer)) == .unchanged)
            let actual = try #require(LongScreenshotPixels(cgImage: buffer.render()))
            let expected = try #require(LongScreenshotPixels(cgImage: framed(0, contentHeight: 696, top: header, bottom: footer)))
            #expect(actual.bytes == expected.bytes)
        }
    }

    @Test func reverseAndSkippedFramesKeepLastGoodImage() throws {
        var buffer = try LongScreenshotAccumulator(first: framed(100))
        #expect(buffer.append(try framed(30)) == .mismatch)
        #expect(buffer.append(try framed(401)) == .mismatch)
        #expect(buffer.append(try framed(161)) == .appended)
        #expect(buffer.frameCount == 2)
        #expect(buffer.height == 531)
    }

    @Test func aSettlingWheelKeepsTheFurthestFrameAndDoesNotDuplicateRows() throws {
        var buffer = try LongScreenshotAccumulator(first: framed(0, contentHeight: 480))
        for offset in [58, 154, 312, 486] {
            #expect(buffer.append(try framed(offset, contentHeight: 480)) == .appended)
        }
        let settling = try framed(485, contentHeight: 480)
        // No recent automatic progress means a backwards scroll must still stop.
        #expect(buffer.append(settling) == .mismatch)
        for _ in 0..<3 {
            #expect(buffer.append(settling, advancedThisStep: 174) == .unchanged)
            #expect(buffer.measurement.delta == -1 && buffer.measurement.mismatch == nil)
        }
        #expect(buffer.frameCount == 5 && buffer.height == 630 + 486)
        #expect(buffer.append(try framed(489, contentHeight: 480)) == .appended)
        #expect(buffer.measurement.delta == 3 && buffer.frameCount == 6)
        let actual = try #require(LongScreenshotPixels(cgImage: buffer.render()))
        let expected = try #require(LongScreenshotPixels(cgImage: framed(0, contentHeight: 480 + 489)))
        let identical = actual.bytes.elementsEqual(expected.bytes)
        #expect(identical)
    }

    @Test func settlingRequiresSmallUnambiguousMotionWithinOneWheelStep() throws {
        var buffer = try LongScreenshotAccumulator(first: framed(0))
        #expect(buffer.append(try framed(90)) == .appended)
        #expect(buffer.append(try framed(88), advancedThisStep: 4) == .mismatch)
        #expect(buffer.measurement.mismatch == .reverse)
        #expect(buffer.append(try framed(82), advancedThisStep: 90) == .mismatch)
        #expect(buffer.measurement.mismatch == .reverse && buffer.measurement.delta == -8)
        #expect(buffer.append(try framed(8000), advancedThisStep: 90) == .mismatch)
        #expect(buffer.append(try framed(91, top: 85), advancedThisStep: 90) == .mismatch)
        #expect(buffer.measurement.mismatch == .dimensions)
        #expect(buffer.frameCount == 2 && buffer.height == 560)
    }

    @Test func periodicRowsCannotDetermineScrollDistance() throws {
        func tiled(_ offset: Int) throws -> CGImage {
            let context = try #require(CGContext(data: nil, width: 240, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let tile = try image(start: 0, height: 50)
            for y in stride(from: -50, to: 400, by: 50) {
                context.draw(tile, in: CGRect(x: 0, y: y + offset, width: 240, height: 50))
            }
            return try #require(context.makeImage())
        }
        var buffer = try LongScreenshotAccumulator(first: tiled(0))
        #expect(buffer.append(try tiled(15)) == .mismatch)
        #expect(buffer.measurement.mismatch == .ambiguous)
        #expect(buffer.frameCount == 1)
    }

    @Test func movedSourceOrMissingWindowPausesCapture() {
        let source = LongCaptureSource(pid: 11, windowID: 20, bounds: CGRect(x: 25, y: 20, width: 200, height: 100))
        var moved = source
        moved.bounds = source.bounds?.offsetBy(dx: 15, dy: 0)
        #expect(!source.matches(moved))
        #expect(!LongCaptureSource(pid: 11, windowID: nil).matches(source))
    }

    @Test func sparseTextKeepsBlankLinesAndFixedBarsAtExport() async throws {
        func page(_ offset: Int, viewport: Int = 376) throws -> CGImage {
            let height = viewport + 124
            let context = try #require(CGContext(data: nil, width: 600, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 600, height: height))
            context.setFillColor(CGColor(gray: 0.1, alpha: 1))
            for line in 0..<30 {
                let y = height - 80 - line * 46 + offset
                context.fill(CGRect(x: 46, y: y, width: 90 + line * 9, height: 12))
                context.fill(CGRect(x: 412, y: y, width: 4 + line * 2, height: 12))
            }
            context.setFillColor(CGColor(gray: 0.32, alpha: 1))
            context.fill(CGRect(x: 0, y: height-60, width: 600, height: 60))
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 64))
            return try #require(context.makeImage())
        }
        let buffer = try LongScreenshotBuffer(first: page(0))
        for offset in [31, 85, 125, 199, 291, 401, 478, 500] {
            let (status, height, _) = await buffer.append(try page(offset))
            #expect(status == .appended)
            #expect(height == 500 + offset)
        }
        let (status, _, _) = await buffer.append(try page(500))
        #expect(status == .unchanged)
        let (image, png) = try await buffer.output()
        let expected = try #require(LongScreenshotPixels(cgImage: page(0, viewport: 876)))
        let actual = try #require(LongScreenshotPixels(cgImage: image))
        #expect(actual.bytes.elementsEqual(expected.bytes))
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(decoded.height == 1000)
        #expect(decoded.width == 600)
    }

    @Test func noScrollExportsFirstViewportWithoutDuplication() async throws {
        let first = try framed(0)
        let buffer = try LongScreenshotBuffer(first: first)
        let (status, _, count) = await buffer.append(first)
        #expect(status == .unchanged)
        #expect(count == 1)
        let (image, _) = try await buffer.output()
        let expected = try #require(LongScreenshotPixels(cgImage: first))
        let output = try #require(LongScreenshotPixels(cgImage: image))
        #expect(output.bytes.elementsEqual(expected.bytes))
    }

    @Test func cursorDoesNotMaskSourceButLockScreenAndOtherWindowsDo() {
        let rect = CGRect(x: 12, y: 32, width: 600, height: 496)
        let point = CGPoint(x: rect.midX, y: rect.midY)
        func entry(_ layer: CGWindowLevelKey, _ number: Int) -> [String: Any] {
            [kCGWindowLayer as String: Int(CGWindowLevelForKey(layer)),
             kCGWindowOwnerPID as String: pid_t(123), kCGWindowNumber as String: CGWindowID(number),
             kCGWindowBounds as String: rect.dictionaryRepresentation]
        }
        let source = entry(.normalWindow, 27)
        #expect(LongCaptureSource.resolve(point, windows: [entry(.cursorWindow, 3), source])?.windowID == 27)
        #expect(LongCaptureSource.resolve(point, windows: [entry(.screenSaverWindow, 4), source]) == nil)
        #expect(LongCaptureSource.resolve(point, windows: [entry(.normalWindow, 91), source])?.windowID == 91)
    }

    @Test func onlyBetterDisplayFullScreenFilterCanPassThroughToTheWindowBelow() {
        let screen = CGRect(x: -2560, y: -120, width: 2560, height: 1440)
        let point = CGPoint(x: screen.midX, y: screen.midY)
        let level = Int(CGWindowLevelForKey(.cursorWindow)) - 1
        func window(_ id: CGWindowID, _ layer: Int, _ rect: CGRect) -> [String: Any] {
            [kCGWindowLayer as String: layer, kCGWindowOwnerPID as String: getpid() + pid_t(id),
             kCGWindowNumber as String: id, kCGWindowAlpha as String: 1.0,
             kCGWindowBounds as String: rect.dictionaryRepresentation]
        }
        let filter = window(1, level, screen)
        let chat = window(2, 0, screen.insetBy(dx: 80, dy: 45))
        let lock = window(3, Int(CGWindowLevelForKey(.screenSaverWindow)), screen)
        func resolve(_ stack: [[String: Any]]) -> CGWindowID? {
            LongCaptureSource.resolve(point, windows: stack, displayAt: { _ in screen },
                bundleID: { $0 == getpid() + 1 ? "pro.betterdisplay.BetterDisplay" : nil })?.windowID
        }
        #expect(resolve([filter, chat]) == 2)
        #expect(resolve([filter, lock, chat]) == nil)
        #expect(resolve([filter, window(4, 0, screen), chat]) == 4)
        #expect(resolve([filter]) == nil)
        #expect(resolve([window(1, level, screen.insetBy(dx: 1, dy: 1)), chat]) == nil)
        #expect(resolve([window(1, level - 1, screen), chat]) == nil)
        #expect(resolve([window(5, level, screen), chat]) == nil)
    }

    @MainActor private func waitForSession(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }

    @Test @MainActor func retryReusesSelectionAndNeverSwitchesWindowsDuringFirstFrame() async throws {
        let suite = "KiriTray.Test.LongCapture." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let rect = CGRect(x: 60, y: 80, width: 240, height: 448)
        let chat = LongCaptureSource(pid: getpid(), windowID: 25, bounds: rect)
        let other = LongCaptureSource(pid: getpid(), windowID: 26, bounds: rect)
        var current: LongCaptureSource?
        let frame = try image(start: 0, height: 448)
        var captures = 0
        var completed = 0
        let session = LongCaptureSession(target: .init(rect: rect, windowID: nil), saveLocation: .init(defaults: defaults),
            sourceAt: { _ in current }, captureFrame: {
                captures += 1
                if captures == 1 { current = other }
                if captures == 2 { throw CaptureError.message("temporary capture error") }
                return frame
            }, completion: { _, _ in completed += 1 })
        defer { session.cancel() }
        // No panel, global event monitor, screen pixels or real scroll events.
        session.beginSampling()
        try await waitForSession { session.canRetrySetup }
        #expect(captures == 0 && !session.ready)
        current = chat
        session.beginSampling()
        try await waitForSession { session.canRetrySetup }
        #expect(captures == 1 && session.dimensions.isEmpty)
        session.beginSampling()
        try await waitForSession { session.canRetrySetup }
        #expect(captures == 1)
        current = chat
        session.beginSampling()
        try await waitForSession { session.canRetrySetup }
        #expect(captures == 2)
        session.beginSampling()
        session.beginSampling()
        try await waitForSession { session.ready }
        #expect(captures == 3 && !session.paused && !session.automatic && session.warning == nil)
        session.cancel()
        session.beginSampling()
        #expect(completed == 1 && !session.canRetrySetup)
    }

    @Test @MainActor func shiftSelectedWindowCannotBeReplacedAndCancelledRetryCannotStart() async throws {
        let suite = "KiriTray.Test.LongCapture." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let rect = CGRect(x: 60, y: 80, width: 240, height: 448)
        var id: CGWindowID = 26
        var captures = 0
        let session = LongCaptureSession(target: .init(rect: rect, windowID: nil, windowIDs: [25]),
            saveLocation: .init(defaults: defaults), sourceAt: { _ in .init(pid: getpid(), windowID: id, bounds: rect) },
            captureFrame: { captures += 1; return try image(start: 0, height: 448) }, completion: { _, _ in })
        session.beginSampling()
        try await waitForSession { session.canRetrySetup }
        id = 25
        session.beginSampling()
        session.cancel()
        try await Task.sleep(for: .milliseconds(220))
        #expect(captures == 0 && !session.ready && !session.canRetrySetup)
    }

    @Test @MainActor func resumeAfterTransientFailurePreservesTheFirstFrame() async throws {
        let suite = "KiriTray.Test.LongCapture." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let rect = CGRect(x: 60, y: 80, width: 240, height: 448)
        let first = try image(start: 0, height: 448)
        let second = try image(start: 95, height: 448)
        var captures = 0
        let session = LongCaptureSession(target: .init(rect: rect, windowID: 25),
            saveLocation: .init(defaults: defaults), sourceAt: { _ in .init(pid: getpid(), windowID: 25, bounds: rect) },
            captureFrame: {
                captures += 1
                if captures == 2 { throw CaptureError.message("temporary capture error") }
                return captures == 1 ? first : second
            }, completion: { _, _ in })
        defer { session.cancel() }
        session.beginSampling()
        try await waitForSession { session.ready }
        let dimensions = session.dimensions
        session.togglePause()
        session.togglePause()
        try await waitForSession { session.paused && session.warning != nil }
        #expect(session.canSample && session.ready && !session.canRetrySetup && session.dimensions == dimensions)
        session.togglePause()
        try await waitForSession { session.dimensions != dimensions }
        #expect(session.dimensions == L10n.tr("frames", "240", "543", "2"))
        #expect(!session.automatic && !session.paused && session.warning == nil)
    }
}
