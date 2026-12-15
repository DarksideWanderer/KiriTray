import AppKit
import Testing
@testable import TAIO

struct FrozenCaptureTests {
    private func frame(origin: CGPoint, scale: Int = 2) throws -> FrozenCapture.Frame {
        let width = 200 * scale, height = 100 * scale
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: height / 2, width: width, height: height / 2))
        return .init(bounds: CGRect(origin: origin, size: CGSize(width: 200, height: 100)), image: try #require(context.makeImage()))
    }

    @Test func hotkeySubmitsScreensBeforeWaitingAndAcceptsOutOfOrderReplies() async throws {
        let left = try frame(origin: CGPoint(x: -200, y: 0))
        let right = try frame(origin: .zero)
        var replies = [(CGImage?) -> Void]()
        let pending = FrozenCapture.Pending(bounds: [left.bounds, right.bounds]) { _, reply in replies.append(reply) }
        #expect(replies.count == 2)
        replies[1](right.image)
        replies[0](left.image)
        let shot = try await pending.result()
        #expect(shot?.frames.map(\.bounds) == [right.bounds, left.bounds])
        let failed = FrozenCapture.Pending(bounds: [left.bounds]) { _, reply in reply(nil) }
        #expect(try await failed.result() == nil)
    }

    @Test func retinaColorAndCropUseSameFrozenFrame() throws {
        let left = try frame(origin: CGPoint(x: -200, y: -50))
        let selection = CGRect(x: -145, y: -30, width: 80, height: 70)
        #expect(left.pixelRect(selection) == CGRect(x: 110, y: 40, width: 160, height: 140))
        let image = try FrozenCapture(frames: [left]).crop(selection)
        #expect(image.width == 160)
        #expect(image.height == 140)
        let result = FrozenCapture.Frame(bounds: selection, image: image)
        let top = CGPoint(x: -120, y: -28), bottom = CGPoint(x: -118, y: 15)
        #expect(result.color(at: top)?.redComponent == 1)
        #expect(result.color(at: bottom)?.blueComponent == 1)
        #expect(left.color(at: top) == result.color(at: top))
        #expect(left.color(at: bottom) == result.color(at: bottom))
        #expect(result.color(at: .zero) == nil)
    }

    @Test func selectedWindowsOnMixedScaleScreensKeepTransparentGap() throws {
        let frozen = FrozenCapture(frames: [try frame(origin: CGPoint(x: -200, y: 0)), try frame(origin: .zero, scale: 1)])
        let rect = CGRect(x: -60, y: 0, width: 120, height: 100)
        let image = try frozen.crop(rect, windows: [CGRect(x: -60, y: 0, width: 50, height: 100),
                                                    CGRect(x: 10, y: 0, width: 50, height: 100)])
        #expect(image.width == 240)
        #expect(image.height == 200)
        let result = FrozenCapture.Frame(bounds: rect, image: image)
        #expect(result.color(at: CGPoint(x: -40, y: 10))?.redComponent == 1)
        #expect(result.color(at: CGPoint(x: 0, y: 50))?.alphaComponent == 0)
        #expect(result.color(at: CGPoint(x: 40, y: 85))?.blueComponent == 1)
    }

    @Test func offscreenWindowClipsToVisiblePixels() throws {
        let frozen = FrozenCapture(frames: [try frame(origin: .zero)])
        let partial = try frozen.crop(CGRect(x: 170, y: 90, width: 200, height: 80))
        #expect(partial.width == 60)
        #expect(partial.height == 20)
        #expect(throws: (any Error).self) { try frozen.crop(CGRect(x: 500, y: 0, width: 100, height: 80)) }
    }
}
