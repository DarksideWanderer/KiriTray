// Compile with Sources/TAIO/LongScreenshot.swift; only reads known PNG samples.
import AppKit
import ImageIO

enum CaptureError: Error { case message(String) }

@main enum CompareLongFrames {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 3 else { fatalError("Expected two PNG paths") }
        func read(_ path: String) -> CGImage {
            let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil)!
            return CGImageSourceCreateImageAtIndex(source, 0, nil)!
        }
        let first = read(args[1]), next = read(args[2])
        let a = LongScreenshotPixels(cgImage: first)!, b = LongScreenshotPixels(cgImage: next)!
        guard a.width == b.width, a.height == b.height else { fatalError("Size mismatch") }
        var candidates: [(Int, Double, Double)] = []
        for shift in 1..<min(a.height - 20, 250) {
            var total = 0, count = 0, matching = 0
            for y in 0..<(a.height-shift) {
                var difference = 0, samples = 0
                for x in stride(from: 0, to: a.width, by: 3) {
                    for channel in 0..<3 {
                        difference += abs(Int(a.bytes[((y+shift)*a.width+x)*4+channel])-Int(b.bytes[(y*b.width+x)*4+channel]))
                        samples += 1
                    }
                }
                total += difference; count += samples
                if Double(difference) / Double(samples) <= 2.5 { matching += 1 }
            }
            candidates.append((shift, Double(total)/Double(count), Double(matching)/Double(a.height-shift)))
        }
        print("Product overlap:", LongScreenshotStitcher.overlap(bottom: first, top: next) as Any)
        if let best = candidates.min(by: { $0.1 < $1.1 }) {
            let overlap = a.height - best.0
            let errors = stride(from: 0, to: overlap, by: max(1, overlap / 80)).map { y -> Double in
                let l = a.rowSignature(y + best.0), r = b.rowSignature(y)
                return Double(zip(l,r).reduce(0) { $0 + abs(Int($1.0)-Int($1.1)) }) / Double(l.count)
            }
            for limit in [1.0, 2.5, 3.0, 4.0] {
                print("sampled row threshold \(limit):", Double(errors.filter { $0 <= limit }.count)/Double(errors.count))
            }
        }
        for (shift, error, ratio) in candidates.sorted(by: { $0.1 < $1.1 }).prefix(8) {
            print("shift=\(shift) mean=\(error) matchingRows=\(ratio)")
        }
    }
}
