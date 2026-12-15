import AppKit

/// Finder copies menu images between processes. Draw in a fixed 16 pt coordinate
/// system and supply complete 1× and 2× bitmaps with their own foreground.
enum MenuIcon: String, CaseIterable {
    case newFile, document, copy, locations, favorite, send, archive, camera
    case reveal, conceal, terminal, storage, settings, main, pause, resume, bar

    private var color: NSColor {
        let rgb: (CGFloat, CGFloat, CGFloat)
        switch self {
        case .newFile, .document, .copy, .send, .main: rgb = (0.08, 0.44, 0.90)
        case .locations, .favorite, .archive: rgb = (0.88, 0.47, 0.06)
        case .camera, .storage, .bar: rgb = (0.40, 0.34, 0.83)
        case .reveal, .conceal, .pause, .resume: rgb = (0.00, 0.53, 0.53)
        case .terminal, .settings: rgb = (0.27, 0.31, 0.39)
        }
        return NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
    }

    private static let cache = NSCache<NSString, NSImage>()

    var image: NSImage {
        if let image = Self.cache.object(forKey: rawValue as NSString) { return image }
        let size = NSSize(width: 16, height: 16)
        let image = NSImage(size: size)
        for scale in [1, 2] {
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16 * scale, pixelsHigh: 16 * scale,
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let context = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else { continue }
            context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            // Use top-left coordinates for the drawing grid.
            context.translateBy(x: 0, y: 16)
            context.scaleBy(x: 1, y: -1)
            let background = color.cgColor
            context.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: size), cornerWidth: 4, cornerHeight: 4, transform: nil))
            context.clip()
            context.setFillColor(background)
            context.fill(CGRect(origin: .zero, size: size))
            context.setFillColor(gray: 1, alpha: 0.1)
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 8))
            drawGlyph(in: context, ink: background)
            rep.size = size
            image.addRepresentation(rep)
        }
        image.isTemplate = false
        Self.cache.setObject(image, forKey: rawValue as NSString)
        return image
    }

    private func drawGlyph(in c: CGContext, ink: CGColor) {
        let white = CGColor(gray: 1, alpha: 1)
        c.setFillColor(white)
        c.setStrokeColor(white)
        c.setLineCap(.round)
        c.setLineJoin(.round)

        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, radius: CGFloat = 1) {
            c.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h),
                             cornerWidth: radius, cornerHeight: radius, transform: nil))
            c.fillPath()
        }
        func line(_ width: CGFloat, _ points: (CGFloat, CGFloat)...) {
            c.setLineWidth(width)
            c.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
            c.strokePath()
        }
        func disc(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) {
            c.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
        }

        switch self {
        case .newFile, .document:
            box(4, 2, 8, 12, radius: 1.5)
            c.setStrokeColor(ink)
            if self == .newFile {
                line(2, (6, 8), (10, 8))
                line(2, (8, 6), (8, 10))
            } else {
                line(1, (6, 5.5), (10, 5.5))
                line(1, (6, 8.5), (9, 8.5))
            }
        case .copy:
            box(3, 5, 7, 9, radius: 1.5)
            c.setFillColor(ink)
            box(5, 2, 9, 10, radius: 2)
            c.setFillColor(white)
            box(6, 2, 7, 9, radius: 1.5)
        case .locations:
            box(2, 3, 5, 4)
            box(2, 5, 12, 8, radius: 1.5)
            c.setStrokeColor(ink)
            line(1, (2, 6.5), (14, 6.5))
        case .favorite:
            c.move(to: CGPoint(x: 8, y: 13.5))
            c.addCurve(to: .init(x: 8, y: 5), control1: .init(x: -3, y: 6), control2: .init(x: 4, y: 0))
            c.addCurve(to: .init(x: 8, y: 13.5), control1: .init(x: 12, y: 0), control2: .init(x: 19, y: 6))
            c.fillPath()
        case .send:
            c.addLines(between: [CGPoint(x: 2, y: 7), .init(x: 14, y: 2), .init(x: 10, y: 14), .init(x: 7, y: 9)])
            c.fillPath()
            c.setStrokeColor(ink)
            line(1, (6.5, 9.5), (11, 5.5))
        case .archive:
            box(2, 3, 12, 3)
            box(3, 7, 10, 6)
            c.setStrokeColor(ink)
            line(1.5, (6.5, 9), (9.5, 9))
        case .camera:
            box(2, 4, 12, 9, radius: 2)
            box(5, 2, 6, 4, radius: 1.5)
            c.setFillColor(ink)
            disc(8, 8, 3)
            c.setFillColor(white)
            disc(8, 8, 1.5)
        case .reveal, .conceal:
            c.move(to: CGPoint(x: 1.5, y: 8))
            c.addQuadCurve(to: .init(x: 14.5, y: 8), control: .init(x: 8, y: -0.5))
            c.addQuadCurve(to: .init(x: 1.5, y: 8), control: .init(x: 8, y: 16.5))
            c.fillPath()
            c.setFillColor(ink)
            disc(8, 8, 2.5)
            c.setFillColor(white)
            disc(8, 8, 1)
            if self == .conceal {
                c.setStrokeColor(ink)
                line(3.5, (3, 3), (13, 13))
                c.setStrokeColor(white)
                line(1.5, (3, 3), (13, 13))
            }
        case .terminal:
            line(2, (4, 5), (7, 8), (4, 11))
            line(2, (9, 11), (12, 11))
        case .storage:
            disc(8, 8, 5.5)
            c.setStrokeColor(ink)
            line(1.5, (8, 2), (8, 8), (14, 8))
            line(1.5, (8, 8), (12, 12))
        case .settings:
            for y in [5, 11] { line(1.5, (3, CGFloat(y)), (13, CGFloat(y))) }
            disc(6, 5, 2.5)
            disc(10, 11, 2.5)
        case .main:
            box(3, 3, 4, 4)
            box(9, 3, 4, 4)
            box(3, 9, 4, 4)
            box(9, 9, 4, 4)
        case .pause:
            box(4, 3, 3, 10)
            box(9, 3, 3, 10)
        case .resume:
            c.addLines(between: [CGPoint(x: 5, y: 3), .init(x: 13, y: 8), .init(x: 5, y: 13)])
            c.fillPath()
        case .bar:
            box(2, 3, 12, 10, radius: 1.5)
            c.setFillColor(ink)
            box(3, 6, 10, 6, radius: 0.5)
        }
    }
}
