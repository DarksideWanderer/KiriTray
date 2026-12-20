import AppKit
import ImageIO
import Testing
@testable import TAIO

@Suite(.serialized)
struct LongCaptureMotionTests {
    enum Media {
        case sidebar, player, wide

        // Top-left document coordinates. Only the player moves with the article.
        func rect(offset: Int, height: Int) -> CGRect {
            switch self {
            case .sidebar: CGRect(x: 590, y: 0, width: 176, height: height)
            case .player: CGRect(x: 159, y: 270 - offset, width: 448, height: 252)
            case .wide: CGRect(x: 33, y: 270 - offset, width: 700, height: 295)
            }
        }
    }

    private let height = 600

    private func article() throws -> CGImage {
        let url = try #require(Bundle.module.url(forResource: "chrome-math", withExtension: "png",
                                                 subdirectory: "Fixtures/LongScreenshot"))
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let page = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return try #require(page.cropping(to: CGRect(x: 0, y: 96, width: 766, height: height + 220)))
    }

    private func canvas(_ width: Int) throws -> CGContext {
        try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }

    private func frame(_ page: CGImage, _ media: Media, offset: Int, tick: Int) throws -> CGImage {
        let ctx = try canvas(page.width)
        let viewport = CGRect(x: 0, y: offset, width: page.width, height: height)
        ctx.draw(try #require(page.cropping(to: viewport)), in: CGRect(origin: .zero, size: viewport.size))
        let rect = media.rect(offset: offset, height: height)
        ctx.translateBy(x: rect.minX, y: CGFloat(height) - rect.maxY)
        ctx.clip(to: CGRect(origin: .zero, size: rect.size))

        // Pan a textured skyline under a changing sky. Every tick changes the
        // whole clip, including rows without foreground objects.
        let light = CGFloat((tick * 7) % 11) / 10
        ctx.setFillColor(CGColor(red: 0.2 + light * 0.7, green: 0.52, blue: 0.94 - light * 0.6, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: rect.size))
        ctx.setFillColor(CGColor(gray: 0.98, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: 17 + 29 * tick, y: Int(rect.height) - 80, width: 50, height: 50))
        for i in 0..<24 {
            let shade = CGFloat((i * 5 + tick) % 13) / 32
            ctx.setFillColor(CGColor(gray: shade, alpha: 1))
            let fraction = CGFloat(2 + i * 7 % 11) / 16
            ctx.fill(CGRect(x: CGFloat(i * 26 - tick * 19), y: 0, width: 26, height: rect.height * fraction))
        }
        return try #require(ctx.makeImage())
    }

    @Test(arguments: [Media.sidebar, .player, .wide])
    func scrollingKeepsTextOutsideAnimatedMedia(_ media: Media) throws {
        let page = try article()
        var capture = try LongScreenshotAccumulator(first: frame(page, media, offset: 0, tick: 0))
        for (index, offset) in [43, 124, 220].enumerated() {
            let next = try frame(page, media, offset: offset, tick: index + 1)
            try #require(capture.append(next) == .appended)
            #expect(capture.height == height + offset)
            let playing = try frame(page, media, offset: offset, tick: index + 6)
            #expect(capture.append(playing, advancedThisStep: capture.measurement.delta) == .unchanged)
        }
        let output = try #require(LongScreenshotPixels(cgImage: capture.render()))
        let reference = try #require(LongScreenshotPixels(cgImage: page))
        try #require(output.width == reference.width && output.height == reference.height)
        let clip = media.rect(offset: 0, height: output.height)
        let differingRow = (0..<output.height).first { y in
            let start = y * output.width * 4
            let end = start + output.width * 4
            let inside = (Int(clip.minY)..<Int(clip.maxY)).contains(y)
            let left = inside ? start + Int(clip.minX) * 4 : end
            let right = inside ? start + Int(clip.maxX) * 4 : end
            return !output.bytes[start..<left].elementsEqual(reference.bytes[start..<left])
                || !output.bytes[right..<end].elementsEqual(reference.bytes[right..<end])
        }
        #expect(differingRow == nil)
    }

    @Test func twoDistantClipsCannotAdvanceOrBlockTheDocument() throws {
        let page = try article()
        func clips(_ offset: Int, _ tick: Int) throws -> CGImage {
            let ctx = try canvas(page.width)
            ctx.draw(page, in: CGRect(x: 0, y: height - page.height + offset, width: page.width, height: page.height))
            ctx.setFillColor(CGColor(gray: CGFloat(tick) / 5, alpha: 1))
            ctx.fill(CGRect(x: 20, y: 520, width: 140, height: 54))
            ctx.fill(CGRect(x: 500, y: 20, width: 220, height: 181))
            return try #require(ctx.makeImage())
        }
        var capture = try LongScreenshotAccumulator(first: clips(0, 0))
        try #require(capture.append(try clips(85, 1)) == .appended)
        #expect(capture.append(try clips(85, 2), advancedThisStep: 85) == .unchanged)
        #expect(capture.append(try clips(85, 3)) == .unchanged)
        #expect(capture.append(try clips(201, 4)) == .appended)
        #expect(capture.height == height + 201 && capture.frameCount == 3)
    }

    @Test func scrollingColumnBetweenFixedPanesCanStartWithoutHistory() throws {
        let page = try article()
        func column(_ offset: Int) throws -> CGImage {
            let ctx = try canvas(page.width)
            let rect = CGRect(x: 0, y: height - page.height, width: page.width, height: page.height)
            ctx.draw(page, in: rect)
            ctx.clip(to: CGRect(x: 240, y: 0, width: 286, height: height))
            ctx.draw(page, in: rect.offsetBy(dx: 0, dy: CGFloat(offset)))
            return try #require(ctx.makeImage())
        }
        var capture = try LongScreenshotAccumulator(first: column(0))
        #expect(capture.append(try column(81)) == .appended)
        #expect(capture.height == height + 81)
    }

    @Test(arguments: [CGRect(x: 150, y: 170, width: 420, height: 250),
                      CGRect(x: 130, y: 55, width: 500, height: 490)])
    func verticalPanInsideAPlayerIsNotAPageScroll(_ clip: CGRect) throws {
        let page = try article()
        func pan(_ offset: Int) throws -> CGImage {
            let ctx = try canvas(page.width)
            let rect = CGRect(x: 0, y: height - page.height, width: page.width, height: page.height)
            ctx.draw(page, in: rect)
            ctx.clip(to: clip)
            ctx.draw(page, in: rect.offsetBy(dx: 0, dy: CGFloat(offset)))
            return try #require(ctx.makeImage())
        }
        let first = try pan(0), next = try pan(81)
        var capture = try LongScreenshotAccumulator(first: first)
        #expect(capture.append(next) == .unchanged)
        #expect(LongScreenshotStitcher.isUnchanged(first, next))
        #expect(LongScreenshotStitcher.overlap(bottom: first, top: next) == nil)
        #expect(capture.frameCount == 1 && capture.height == height)
    }

    @Test func playbackAfterScrollKeepsLastAcceptedFrameAndCanResume() throws {
        let page = try article()
        let first = try frame(page, .player, offset: 0, tick: 0)
        let second = try frame(page, .player, offset: 96, tick: 1)
        var capture = try LongScreenshotAccumulator(first: first)
        try #require(capture.append(second) == .appended)
        let output = try capture.render()
        func player(_ image: CGImage, offset: Int) throws -> [UInt8] {
            let rect = Media.player.rect(offset: offset, height: image.height)
            let crop = try #require(image.cropping(to: rect))
            return try #require(LongScreenshotPixels(cgImage: crop)).bytes
        }
        // A player that fits inside both viewports should not be torn in two.
        let stitched = try player(output, offset: 0)
        let intact = try stitched == player(first, offset: 0) || stitched == player(second, offset: 96)
        #expect(intact)
        let before = try #require(LongScreenshotPixels(cgImage: output))
        for (tick, advanced) in [(2, 96), (3, 0)] {
            let next = try frame(page, .player, offset: 96, tick: tick)
            #expect(capture.append(next, advancedThisStep: advanced) == .unchanged)
        }
        #expect(capture.frameCount == 2 && capture.height == height + 96)
        let after = try #require(LongScreenshotPixels(cgImage: capture.render()))
        #expect(after.bytes.elementsEqual(before.bytes))
        #expect(capture.append(try frame(page, .player, offset: 168, tick: 4)) == .appended)
        #expect(capture.height == height + 168)
    }

    @Test func unrelatedNoiseAndReverseScrollRejectWithoutReplacingAnchor() throws {
        let page = try article()
        var capture = try LongScreenshotAccumulator(first: frame(page, .player, offset: 96, tick: 0))
        let noise = try canvas(page.width)
        var seed: UInt32 = 42
        for y in stride(from: 0, to: height, by: 10) {
            for x in stride(from: 0, to: page.width, by: 10) {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                noise.setFillColor(CGColor(gray: CGFloat(seed >> 24) / 255, alpha: 1))
                noise.fill(CGRect(x: x, y: y, width: 10, height: 10))
            }
        }
        let unrelated = try #require(noise.makeImage())
        #expect(capture.append(unrelated) == .mismatch)
        #expect(capture.append(try frame(page, .player, offset: 24, tick: 1)) == .mismatch)
        #expect(capture.frameCount == 1 && capture.height == height)
        #expect(capture.append(try frame(page, .player, offset: 152, tick: 2)) == .appended)
        #expect(capture.height == height + 56)
    }
}
