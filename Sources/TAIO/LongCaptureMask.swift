import AppKit

/// Persistent outside shading; mouse/scroll events pass through to the source.
@MainActor
final class LongCaptureMask {
    private var panels: [NSPanel] = []
    func show(region: CGRect) {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let cocoaRegion = CaptureGeometry.quartzRect(region, primaryHeight: primaryHeight)
        for screen in NSScreen.screens {
            let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .floating; panel.backgroundColor = .clear; panel.isOpaque = false; panel.hasShadow = false
            panel.ignoresMouseEvents = true; panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.setAccessibilityElement(false)
            let view = LongCaptureMaskView(frame: CGRect(origin: .zero, size: screen.frame.size))
            view.region = cocoaRegion.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
            view.setAccessibilityElement(false)
            panel.contentView = view
            panel.orderFrontRegardless(); panels.append(panel)
        }
    }
    func close() {
        for panel in panels { panel.orderOut(nil); panel.contentView = nil; panel.close() }
        panels.removeAll()
    }
}

private final class LongCaptureMaskView: NSView {
    var region = CGRect.zero
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.24).setFill(); bounds.fill()
        let hole = region.intersection(bounds)
        guard !hole.isNull else { return }
        NSColor.clear.setFill(); hole.fill(using: .copy)
        NSColor.controlAccentColor.setStroke()
        let outline = NSBezierPath(rect: hole.insetBy(dx: -1, dy: -1))
        outline.lineWidth = 2; outline.stroke()
    }
}
