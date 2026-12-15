import AppKit

// Reproducible vector drawing, using TAIO's existing four-tools/grid motif.
let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
for (name, pixels) in [("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64), ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512), ("icon_512x512", 512), ("icon_512x512@2x", 1024)] {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                  isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let graphics = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    let scale = CGFloat(pixels) / 1024
    graphics.cgContext.scaleBy(x: scale, y: scale)
    let body = NSBezierPath(roundedRect: CGRect(x: 96, y: 96, width: 832, height: 832), xRadius: 188, yRadius: 188)
    // Dock supplies its own shadow. An asset shadow reaches the canvas edge
    // and leaves a clipped translucent rectangle against the Dock material.
    NSGradient(starting: NSColor(calibratedRed: 0.20, green: 0.55, blue: 1, alpha: 1),
               ending: NSColor(calibratedRed: 0.12, green: 0.24, blue: 0.75, alpha: 1))!.draw(in: body, angle: -70)
    let cells: [(CGFloat, CGFloat, CGFloat)] = [(284, 528, 1), (528, 528, 0.78), (284, 284, 0.78), (528, 284, 1)]
    for (x, y, alpha) in cells {
        NSColor.white.withAlphaComponent(alpha).setFill()
        NSBezierPath(roundedRect: CGRect(x: x, y: y, width: 212, height: 212), xRadius: 49, yRadius: 49).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using: .png, properties: [:])!.write(to: destination.appendingPathComponent(name + ".png"))
}
