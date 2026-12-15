import AppKit
import SwiftUI

enum ScreenshotShellStyle: String, CaseIterable, Identifiable {
    case none
    case macBook
    case iMac
    case iPhone
    case iPad

    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: L10n.tr("no.frame")
        case .macBook: "MacBook"
        case .iMac: "iMac"
        case .iPhone: "iPhone"
        case .iPad: "iPad"
        }
    }
    var symbol: String {
        switch self {
        case .none: "rectangle.dashed"
        case .macBook: "laptopcomputer"
        case .iMac: "desktopcomputer"
        case .iPhone: "iphone"
        case .iPad: "ipad"
        }
    }
}

enum ScreenshotShellRenderer {
    static func render(_ source: NSImage, style: ScreenshotShellStyle) -> NSImage? {
        guard style != .none, source.size.width > 0, source.size.height > 0 else { return source }
        switch style {
        case .none:
            return source
        case .macBook:
            return renderMacBook(source)
        case .iMac:
            return renderIMac(source)
        case .iPhone:
            return renderMobile(source, style: .iPhone)
        case .iPad:
            return renderMobile(source, style: .iPad)
        }
    }

    private static func renderMacBook(_ source: NSImage) -> NSImage? {
        let screenPadding: CGFloat = 30
        let baseHeight: CGFloat = 34
        let width = source.size.width + screenPadding * 2
        let height = source.size.height + screenPadding * 2 + baseHeight
        return NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            NSColor.windowBackgroundColor.withAlphaComponent(0.98).setFill()
            let body = NSBezierPath(roundedRect: NSRect(x: 0, y: baseHeight, width: width, height: height - baseHeight), xRadius: 22, yRadius: 22)
            body.fill()

            NSColor.black.setFill()
            NSBezierPath(roundedRect: NSRect(x: screenPadding - 9, y: baseHeight + screenPadding - 9, width: source.size.width + 18, height: source.size.height + 18), xRadius: 10, yRadius: 10).fill()
            source.draw(in: NSRect(x: screenPadding, y: baseHeight + screenPadding, width: source.size.width, height: source.size.height), from: .zero, operation: .sourceOver, fraction: 1)

            let notch = NSBezierPath(roundedRect: NSRect(x: width / 2 - 55, y: height - 27, width: 110, height: 18), xRadius: 9, yRadius: 9)
            NSColor.black.setFill(); notch.fill()

            NSColor.controlColor.setFill()
            let base = NSBezierPath()
            base.move(to: NSPoint(x: width * 0.13, y: baseHeight))
            base.line(to: NSPoint(x: width * 0.87, y: baseHeight))
            base.line(to: NSPoint(x: width * 0.94, y: 0))
            base.line(to: NSPoint(x: width * 0.06, y: 0))
            base.close()
            base.fill()
            NSColor.separatorColor.setStroke(); base.lineWidth = 1; base.stroke()
            return true
        }
    }

    private static func renderIMac(_ source: NSImage) -> NSImage? {
        let padding: CGFloat = 34
        let standHeight: CGFloat = 94
        let width = source.size.width + padding * 2
        let height = source.size.height + padding * 2 + standHeight
        return NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            NSColor.windowBackgroundColor.setFill()
            let body = NSBezierPath(roundedRect: NSRect(x: 0, y: standHeight, width: width, height: height - standHeight), xRadius: 24, yRadius: 24)
            body.fill()
            NSColor.black.setFill()
            NSBezierPath(roundedRect: NSRect(x: padding - 10, y: standHeight + padding - 10, width: source.size.width + 20, height: source.size.height + 20), xRadius: 12, yRadius: 12).fill()
            source.draw(in: NSRect(x: padding, y: standHeight + padding, width: source.size.width, height: source.size.height), from: .zero, operation: .sourceOver, fraction: 1)
            NSColor.controlColor.setFill()
            NSBezierPath(roundedRect: NSRect(x: width / 2 - 34, y: 34, width: 68, height: standHeight - 20), xRadius: 12, yRadius: 12).fill()
            NSBezierPath(roundedRect: NSRect(x: width / 2 - 120, y: 6, width: 240, height: 28), xRadius: 14, yRadius: 14).fill()
            return true
        }
    }

    private static func renderMobile(_ source: NSImage, style: ScreenshotShellStyle) -> NSImage? {
        let padding: CGFloat = style == .iPhone ? 14 : 22
        let radius: CGFloat = style == .iPhone ? 44 : 28
        let width = source.size.width + padding * 2
        let height = source.size.height + padding * 2
        return NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: width, height: height), xRadius: radius, yRadius: radius).fill()
            source.draw(in: NSRect(x: padding, y: padding, width: source.size.width, height: source.size.height), from: .zero, operation: .sourceOver, fraction: 1)
            NSColor.black.setFill()
            if style == .iPhone {
                NSBezierPath(roundedRect: NSRect(x: width / 2 - 48, y: height - 24, width: 96, height: 16), xRadius: 8, yRadius: 8).fill()
            }
            return true
        }
    }
}
