import AppKit
import Foundation

struct LongScreenshotPixels {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    init?(cgImage: CGImage, maximumWidth: Int = .max) {
        width = min(cgImage.width, maximumWidth)
        height = cgImage.height
        guard width > 0, height > 0 else { return nil }
        let bytesPerRow = width * 4
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return nil }
        context.interpolationQuality = width == cgImage.width ? .none : .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        bytes = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: bytesPerRow * height))
    }

    func rowSignature(_ y: Int, samples: Int = 72) -> [UInt8] {
        guard y >= 0, y < height else { return [] }
        let stride = max(1, width / samples)
        var result: [UInt8] = []
        result.reserveCapacity(samples * 3)
        for x in Swift.stride(from: 0, to: width, by: stride) {
            let offset = (y * width + x) * 4
            result.append(bytes[offset])
            result.append(bytes[offset + 1])
            result.append(bytes[offset + 2])
        }
        return result
    }
}

private extension SIMD8 where Scalar == Int32 {
    var wrappingSumOfMagnitudes: Int32 {
        (pointwiseMax(self, .zero) &- pointwiseMin(self, .zero)).wrappedSum()
    }
}

/// Only the horizontal axis is sampled. Every source row remains addressable
/// so a one-pixel displacement still produces an integral seam on Retina.
struct LongCaptureSample {
    let pixels: LongScreenshotPixels
    let signatures: [SIMD8<Int32>]

    init?(_ image: CGImage) {
        guard let pixels = LongScreenshotPixels(cgImage: image, maximumWidth: 144) else { return nil }
        self.pixels = pixels
        signatures = Self.signatures(pixels)
    }

    func difference(_ y: Int, _ other: Self, _ row: Int) -> Double {
        let stride = pixels.width * 4
        // Skip narrow scroll indicators at the edges of the viewport.
        let inset = (pixels.width / 32) * 4
        let length = stride - 2 * inset
        return pixels.bytes.withUnsafeBufferPointer { lhs in
            other.pixels.bytes.withUnsafeBufferPointer { rhs in
                let left = lhs.baseAddress! + y * stride + inset
                let right = rhs.baseAddress! + row * stride + inset
                if memcmp(left, right, length) == 0 { return 0 }
                var sum = 0
                for i in 0..<length { sum += abs(Int(left[i]) - Int(right[i])) }
                return Double(sum) / Double(length / 4 * 3)
            }
        }
    }

    /// Stationary chrome has very little same-position error. A blinking caret
    /// or a small clock change is insufficient evidence of vertical motion.
    struct Motion {
        let rows: Range<Int>
        let errors: [Double]
    }

    func motion(comparedTo other: Self) -> Motion? {
        let height = pixels.height
        var first = height, last = 0, count = 0
        let errors = (0..<height).map { difference($0, other, $0) }
        for y in 0..<height where errors[y] >= 0.8 {
            first = min(first, y)
            last = y
            count += 1
        }
        guard count >= max(5, height / 60), last - first >= min(18, height / 3) else { return nil }
        return Motion(rows: first..<(last + 1), errors: errors)
    }

    // Nominate displacements using edge and colour evidence rather than
    // counting matching white pixels. This bounds full row checks on tall,
    // mostly blank pages. Preserve vertical resolution even on Retina.
    private static func signatures(_ pixels: LongScreenshotPixels) -> [SIMD8<Int32>] {
        var result = [SIMD8<Int32>](repeating: .zero, count: pixels.height)
        let inset = pixels.width / 32
        let columns = pixels.width - 2 * inset
        pixels.bytes.withUnsafeBufferPointer { data in
            for row in 0..<pixels.height {
                let start = (row * pixels.width + inset) * 4
                for segment in 0..<8 {
                    let left = segment * columns / 8
                    let right = (segment + 1) * columns / 8
                    var total = 0
                    for x in left..<right {
                        let i = start + x * 4
                        total += Int(data[i]) + 2 * Int(data[i+1]) + Int(data[i+2])
                    }
                    result[row][segment] = Int32(total / max(1, right - left))
                }
            }
        }
        return result
    }

    private func candidates(_ next: Self, moving motion: Motion, maximum: Int) -> [Int] {
        let rows = motion.rows
        let left = signatures, right = next.signatures
        let changed = rows.filter { motion.errors[$0] >= 0.8 }
        let hop = max(1, (changed.count + 47) / 48)
        let anchors = stride(from: 0, to: changed.count, by: hop).map { changed[$0] }
        var ranks = [(delta: Int, cost: Double)]()
        for delta in 1...maximum {
            if delta % 32 == 0 && Task.isCancelled { return [] }
            var sum = 0, count = 0
            for y in anchors {
                if y+delta < rows.upperBound {
                    sum += min(720, Int((left[y+delta] &- right[y]).wrappingSumOfMagnitudes))
                    count += 1
                }
                if y-delta >= rows.lowerBound {
                    sum += min(720, Int((left[y] &- right[y-delta]).wrappingSumOfMagnitudes))
                    count += 1
                }
            }
            if count >= 3 { ranks.append((delta, Double(sum) / Double(count))) }
        }
        return ranks.sorted { $0.cost == $1.cost ? $0.delta < $1.delta : $0.cost < $1.cost }
            .prefix(16).map(\.delta)
    }

    private func match(_ next: Self, moving motion: Motion) -> Result<LongCaptureMatch, LongCaptureMismatch> {
        let moving = motion.rows
        let minimum = max(20, (moving.count * 3 + 9) / 10)
        guard moving.count > minimum else { return .failure(.insufficientRows) }
        var best: LongCaptureMatch?
        var bestScore = Double.infinity, runnerUp = Double.infinity
        for delta in candidates(next, moving: motion, maximum: moving.count - minimum) {
            if Task.isCancelled { return .failure(.cancelled) }
            let overlap = moving.count - delta
            var error = 0.0, baseline = 0.0, evidence = 0, compared = 0
            var first = Int.max, last = 0, outliers = 0, precise = 0
            var seam = moving.lowerBound + overlap / 2
            var seamCost = Double.infinity
            for y in moving.lowerBound..<(moving.upperBound - delta) {
                let aligned = difference(y + delta, next, y)
                let original = max(motion.errors[y], motion.errors[y+delta])
                // Use a quiet row near the middle, away from moving overlays.
                let distance = abs(y - moving.lowerBound - overlap / 2)
                if distance <= overlap / 4 {
                    let cost = aligned + Double(distance) / Double(overlap)
                    if cost < seamCost { seamCost = cost; seam = y }
                }
                guard original >= 0.65 || aligned >= 0.65 else { continue }
                compared += 1
                error += min(aligned, 10)
                baseline += min(original, 10)
                if aligned > max(5, original * 0.8) { outliers += 1 }
                if original >= aligned + 0.65 && aligned <= min(2.6, max(1.2, original * 0.6)) {
                    evidence += 1
                    if aligned < 1.25 { precise += 1 }
                    first = min(first, y); last = y
                }
            }
            guard precise >= max(3, evidence / 4), error <= 2.35 * Double(compared), evidence >= max(4, compared / 4), last - first >= min(16, overlap / 4),
                  outliers <= max(2, compared / 5), error <= baseline * 0.46 else { continue }
            let score = error / Double(compared)
            if score < bestScore {
                runnerUp = bestScore
                bestScore = score
                best = LongCaptureMatch(delta: delta, seam: seam, score: score)
            } else {
                runnerUp = min(runnerUp, score)
            }
        }
        guard let best else { return .failure(.noOverlap) }
        guard runnerUp > bestScore + max(0.025, bestScore * 0.08) else { return .failure(.ambiguous) }
        return .success(best)
    }

    func alignment(_ next: Self, moving motion: Motion, advanced: Bool = false,
                   consumed: Int = 0, tracking: [UInt8] = []) -> Result<LongCaptureMatch, LongCaptureMismatch> {
        if stationaryOutsideAnimation(next, moving: motion, tracking: tracking) {
            return .success(LongCaptureMatch(delta: 0, seam: 0, score: 0))
        }
        let forward = match(next, moving: motion)
        switch forward {
        case .failure(.noOverlap), .failure(.insufficientRows):
            // Vote for both directions once the stationary check has failed.
            if let local = regionMatch(next, moving: motion, consumed: consumed) { return .success(local) }
            if advanced, case .success(let reverse) = next.match(self, moving: motion) {
                return .success(reverse.reversed)
            }
        case .success(let candidate):
            if candidate.score > 0.025, case .success(let reverse) = next.match(self, moving: motion),
               reverse.score <= candidate.score + 0.025 {
                guard reverse.score + 0.025 < candidate.score else { return .failure(.ambiguous) }
                return .success(reverse.reversed)
            }
        default: break
        }
        return forward
    }
}

struct LongCaptureMatch {
    let delta: Int
    // Cut INSIDE matching content, never on the boundary of a fixed bar.
    // The leading portion comes from the first frame, the footer from the last.
    let seam: Int
    let score: Double
    var reversed: Self { Self(delta: -delta, seam: 0, score: score) }
}

enum LongScreenshotStitcher {
    static func overlap(bottom previous: CGImage, top next: CGImage) -> Int? {
        guard previous.width == next.width, previous.height == next.height,
              let a = LongCaptureSample(previous), let b = LongCaptureSample(next),
              let moving = a.motion(comparedTo: b), case let .success(match) = a.alignment(b, moving: moving),
              match.delta > 0 else { return nil }
        return previous.height - match.delta
    }

    static func isUnchanged(_ first: CGImage, _ second: CGImage) -> Bool {
        guard first.width == second.width, first.height == second.height,
              let a = LongCaptureSample(first), let b = LongCaptureSample(second) else { return false }
        guard let moving = a.motion(comparedTo: b) else { return true }
        return a.stationaryOutsideAnimation(b, moving: moving)
    }

    static func stitch(top: CGImage, bottom: CGImage, overlap: Int) -> CGImage? {
        guard var buffer = try? LongScreenshotAccumulator(first: top),
              buffer.append(bottom) == .appended, buffer.height == top.height + bottom.height - overlap else { return nil }
        return try? buffer.render()
    }
}

enum LongScreenshotAppendResult: Equatable { case appended, unchanged, mismatch, limit }

enum LongCaptureMismatch: String, Error {
    case dimensions, insufficientRows, noOverlap, ambiguous, reverse, seam, cancelled
}

/// Numeric evidence only. Never retain pixels, titles or application identifiers here.
struct LongCaptureMeasurement: Sendable {
    var mismatch: LongCaptureMismatch?
    var motionSpan = 0
    var delta = 0
}

/// Match adjacent viewports, store only new rows, render the final bitmap once.
struct LongScreenshotAccumulator {
    private var previous: CGImage
    private var sample: LongCaptureSample?
    private var tracking: [UInt8] = []
    private var consumed = 0
    private var pieces: [CGImage] = []
    private(set) var height: Int
    private(set) var frameCount = 1
    private(set) var measurement = LongCaptureMeasurement()
    let width: Int
    let maximumHeight: Int
    let maximumPixels: Int

    init(first: CGImage, maximumHeight: Int = 32_000, maximumPixels: Int = 40_000_000) throws {
        guard first.width > 0, first.height > 24, first.height <= maximumHeight,
              first.width <= maximumPixels / first.height else { throw CaptureError.message(L10n.tr("capture.too.large.reduce.the.selection")) }
        previous = first; width = first.width; height = first.height
        self.maximumHeight = maximumHeight; self.maximumPixels = maximumPixels
    }

    mutating func append(_ next: CGImage, advancedThisStep: Int = 0) -> LongScreenshotAppendResult {
        measurement = LongCaptureMeasurement()
        guard next.width == previous.width, next.height == previous.height else {
            measurement.mismatch = .dimensions
            return .mismatch
        }
        if sample == nil { sample = LongCaptureSample(previous) }
        guard let sample, let incoming = LongCaptureSample(next) else { return .limit }
        guard let moving = sample.motion(comparedTo: incoming) else { return .unchanged }
        measurement.motionSpan = moving.rows.count
        let alignment = sample.alignment(incoming, moving: moving, advanced: advancedThisStep > 0,
                                         consumed: consumed, tracking: tracking)
        let match: LongCaptureMatch
        switch alignment {
        case .success(let candidate): match = candidate
        case .failure(let reason):
            measurement.mismatch = reason
            return .mismatch
        }
        measurement.delta = match.delta
        if match.delta == 0 { return .unchanged }
        if match.delta < 0 {
            // Ignore only a small settling motion from this very wheel step.
            // Keep the furthest frame as the anchor for the next forward move.
            let tolerance = min(6, advancedThisStep / 4, previous.height / 60)
            if frameCount > 1, -match.delta <= tolerance { return .unchanged }
            measurement.mismatch = .reverse
            return .mismatch
        }
        guard height + match.delta <= maximumHeight, height + match.delta <= maximumPixels / width else { return .limit }
        let seam = max(match.seam, consumed - match.delta)
        guard seam + match.delta < moving.rows.upperBound else {
            measurement.mismatch = .seam
            return .mismatch
        }
        let rows = seam + match.delta - consumed
        if rows > 0 {
            // Copy instead of retaining a crop backed by the full viewport.
            guard let crop = previous.cropping(to: CGRect(x: 0, y: consumed, width: width, height: rows)),
                  let context = CGContext(data: nil, width: width, height: rows, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .limit }
            context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: rows))
            guard let piece = context.makeImage() else { return .limit }
            pieces.append(piece)
        }
        tracking = sample.scrollingLandmarks(incoming, delta: match.delta)
        self.sample = incoming
        previous = next
        consumed = seam
        height += match.delta
        frameCount += 1
        return .appended
    }

    func render() throws -> CGImage {
        try Task.checkCancellation()
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CaptureError.message(L10n.tr("insufficient.memory.reduce.the.selection"))
        }
        var y = height
        for piece in pieces {
            try Task.checkCancellation()
            y -= piece.height
            context.draw(piece, in: CGRect(x: 0, y: y, width: width, height: piece.height))
        }
        guard y == previous.height - consumed,
              let tail = previous.cropping(to: CGRect(x: 0, y: consumed, width: width, height: y)) else {
            throw CaptureError.message(L10n.tr("cannot.render.final.segment"))
        }
        context.draw(tail, in: CGRect(x: 0, y: 0, width: width, height: y))
        guard let image = context.makeImage() else { throw CaptureError.message(L10n.tr("cannot.create.scrolling.capture")) }
        return image
    }
}

actor LongScreenshotBuffer {
    private var accumulator: LongScreenshotAccumulator
    var height: Int { accumulator.height }
    init(first: CGImage) throws { accumulator = try LongScreenshotAccumulator(first: first) }
    var measurement: LongCaptureMeasurement { accumulator.measurement }
    func append(_ image: CGImage, advancedThisStep: Int = 0) -> (LongScreenshotAppendResult, Int, Int) {
        let result = accumulator.append(image, advancedThisStep: advancedThisStep)
        return (result, accumulator.height, accumulator.frameCount)
    }
    func output() throws -> (CGImage, Data) {
        let image = try accumulator.render()
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw CaptureError.message(L10n.tr("cannot.encode.scrolling.capture"))
        }
        try Task.checkCancellation()
        return (image, data)
    }
}
