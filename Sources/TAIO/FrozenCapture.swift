import AppKit
import ScreenCaptureKit

/// A single screenshot session owns these frames. All rectangles are Quartz
/// global coordinates in points, with the origin at the top of the main display.
struct FrozenCapture {
    struct Frame {
        let bounds: CGRect
        let image: CGImage

        var scale: CGFloat { CGFloat(image.width) / bounds.width }

        func pixelRect(_ rect: CGRect) -> CGRect {
            let clipped = rect.intersection(bounds)
            guard !clipped.isNull else { return .null }
            let sy = CGFloat(image.height) / bounds.height
            return CGRect(x: (clipped.minX - bounds.minX) * scale,
                          y: (clipped.minY - bounds.minY) * sy,
                          width: clipped.width * scale, height: clipped.height * sy).integral
        }

        func color(at point: CGPoint) -> NSColor? {
            guard bounds.contains(point) else { return nil }
            let x = floor((point.x - bounds.minX) * scale)
            let y = floor((point.y - bounds.minY) * CGFloat(image.height) / bounds.height)
            guard let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
                  let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return NSColor(srgbRed: CGFloat(bytes[0])/255, green: CGFloat(bytes[1])/255,
                           blue: CGFloat(bytes[2])/255, alpha: CGFloat(bytes[3])/255)
        }
    }

    let frames: [Frame]

    /// Issue all display requests in the hotkey callback, before changing focus,
    /// ordering windows or awaiting a shareable-content enumeration.
    struct Pending {
        let stream: AsyncStream<Frame?>
        let count: Int

        init(bounds: [CGRect], request: (CGRect, @escaping (CGImage?) -> Void) -> Void) {
            let (stream, continuation) = AsyncStream<Frame?>.makeStream()
            self.stream = stream
            count = bounds.count
            for rect in bounds {
                request(rect) { image in
                    continuation.yield(image.map { Frame(bounds: rect, image: $0) })
                }
            }
        }

        func result() async throws -> FrozenCapture? {
            guard count > 0 else { return nil }
            var frames: [Frame] = []
            for await frame in stream {
                try Task.checkCancellation()
                guard let frame else { return nil }
                frames.append(frame)
                if frames.count == count { return FrozenCapture(frames: frames) }
            }
            try Task.checkCancellation()
            return nil
        }
    }

    @MainActor static func requestImmediate() -> Pending? {
        guard #available(macOS 15.2, *), let top = NSScreen.screens.first?.frame.maxY else { return nil }
        let bounds = NSScreen.screens.map { CaptureGeometry.quartzRect($0.frame, primaryHeight: top) }
        return Pending(bounds: bounds) { rect, receive in
            SCScreenshotManager.captureImage(in: rect) { image, _ in receive(image) }
        }
    }

    static func take(showsCursor: Bool) async throws -> Self {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let own = content.windows.filter { $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier }
        return try await withThrowingTaskGroup(of: Frame.self) { group in
            for display in content.displays {
                group.addTask {
                    let filter = SCContentFilter(display: display, excludingWindows: own)
                    let config = SCStreamConfiguration()
                    let scale = CGFloat(filter.pointPixelScale)
                    config.width = Int((display.frame.width * scale).rounded())
                    config.height = Int((display.frame.height * scale).rounded())
                    config.showsCursor = showsCursor
                    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    return Frame(bounds: display.frame, image: image)
                }
            }
            var frames: [Frame] = []
            for try await frame in group { frames.append(frame) }
            guard !frames.isEmpty else { throw CaptureError.message(L10n.tr("no.display.to.freeze")) }
            return Self(frames: frames)
        }
    }

    /// Crop the visible frozen pixels, including Shift-selected windows.
    /// Copy the result so a tiny capture cannot pin a whole display in memory.
    func crop(_ rect: CGRect, windows: [CGRect] = []) throws -> CGImage {
        let visible = frames.filter { $0.bounds.intersects(rect) }
        guard let scale = visible.map(\.scale).max(), rect.width > 0, rect.height > 0 else {
            throw CaptureError.message(L10n.tr("selection.outside.frozen.frame.select.again"))
        }
        let clipped = visible.reduce(CGRect.null) { $0.union($1.bounds.intersection(rect)) }
        let width = Int((clipped.width * scale).rounded()), height = Int((clipped.height * scale).rounded())
        guard width > 0, height > 0, width <= 100_000_000 / height,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: visible.first?.image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CaptureError.message(L10n.tr("selection.too.large.to.capture"))
        }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        for frame in visible {
            for region in windows.isEmpty ? [clipped] : windows {
                let slice = frame.bounds.intersection(region).intersection(clipped)
                guard !slice.isEmpty, let crop = frame.image.cropping(to: frame.pixelRect(slice)) else { continue }
                let destination = CGRect(x: (slice.minX - clipped.minX) * scale, y: (clipped.maxY - slice.maxY) * scale,
                                         width: slice.width * scale, height: slice.height * scale)
                context.draw(crop, in: destination)
            }
        }
        guard let image = context.makeImage() else { throw CaptureError.message(L10n.tr("cannot.capture.frozen.frame")) }
        return image
    }
}
