import AppKit
import Darwin

/// Use a separate process per run. Exercise the same fixed-size drawing surface
/// for both the previous NSImage file path and the bounded ImageIO path.
@main
struct FilePreviewBenchmark {
    private static func footprint() -> Double {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        precondition(status == 0)
        return Double(info.ri_phys_footprint) / 1_048_576
    }

    static func generate(at url: URL, index: Int) throws {
        let bitmap = CGContext(data: nil, width: 2560, height: 1440, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for i in 0..<1440 {
            let shade = CGFloat((i + index) % 255) / 255
            bitmap.setFillColor(red: shade, green: 1 - shade, blue: 0.45, alpha: 1)
            bitmap.fill(CGRect(x: 0, y: i, width: 2560, height: 1))
        }
        let output = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(output, bitmap.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(output))
    }

    @MainActor static func main() async throws {
        let mode = CommandLine.arguments.last!
        guard ["full", "preview"].contains(mode) else { exit(2) }
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = (0..<8).map { directory.appending(path: "\($0).png") }
        for (index, url) in files.enumerated() { try autoreleasepool { try generate(at: url, index: index) } }
        let target = CGContext(data: nil, width: 84, height: 84, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let graphics = NSGraphicsContext(cgContext: target, flipped: false)
        let before = footprint()
        let start = DispatchTime.now().uptimeNanoseconds
        var retained: [NSImage] = []
        for url in files {
            let image: NSImage
            if mode == "full" {
                image = NSImage(contentsOf: url)!
            } else {
                let frame = await FilePreviewDecoder.shared.read(url, maxPixels: 96)!
                precondition(frame.width <= 96 && frame.height <= 96)
                image = NSImage(cgImage: frame, size: .zero)
            }
            autoreleasepool {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = graphics
                image.draw(in: CGRect(x: 0, y: 0, width: 84, height: 84))
                NSGraphicsContext.restoreGraphicsState()
            }
            retained.append(image)
        }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        let after = withExtendedLifetime(retained) { footprint() }
        print(mode, String(format: "images=8 before_MiB=%.2f loaded_MiB=%.2f delta_MiB=%.2f elapsed_ms=%.2f",
                           before, after, after - before, ms))
    }
}
