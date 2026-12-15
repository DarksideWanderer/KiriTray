import AppKit
import ApplicationServices

/// Only value snapshots cross back to the main actor; AX IPC stays on a worker.
enum MenuBarAccessibilityReader {
    struct Application: Sendable, Codable {
        let pid: pid_t
        let name: String
    }
    struct Item: Sendable, Codable {
        let pid: pid_t
        let applicationName: String
        let title: String
        let identityTitle: String
        let help: String?
        let position: CGPoint?
        let size: CGSize?
    }

    static func items(in applications: [Application]) throws -> [Item] {
        guard AXIsProcessTrusted() else { return [] }
        let deadline = ProcessInfo.processInfo.systemUptime + 1
        var result: [Item] = []
        for application in applications {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { break }
            let app = AXUIElementCreateApplication(application.pid)
            AXUIElementSetMessagingTimeout(app, 0.1)
            guard let menu = element(attribute(app, kAXExtrasMenuBarAttribute)) else { continue }
            AXUIElementSetMessagingTimeout(menu, 0.1)
            let children = attribute(menu, kAXChildrenAttribute) as? [AXUIElement] ?? []
            for (index, child) in children.prefix(128).enumerated() {
                try Task.checkCancellation()
                guard ProcessInfo.processInfo.systemUptime < deadline else { break }
                AXUIElementSetMessagingTimeout(child, 0.1)
                guard (attribute(child, kAXRoleAttribute) as? String) == kAXMenuBarItemRole else { continue }
                let suppliedTitle = (attribute(child, kAXTitleAttribute) as? String)
                    ?? (attribute(child, kAXDescriptionAttribute) as? String)
                // Retain the original cache identity for items with no title from macOS.
                result.append(Item(pid: application.pid, applicationName: application.name,
                                   title: suppliedTitle ?? L10n.tr("menu.bar.item", "\(index + 1)"),
                                   identityTitle: suppliedTitle ?? "菜单栏项目 \(index + 1)",
                                   help: attribute(child, kAXHelpAttribute) as? String,
                                   position: point(child), size: size(child)))
            }
        }
        return result
    }

    static func menuRightEdge(pid: pid_t) -> CGFloat? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard let menu = element(attribute(app, kAXMenuBarAttribute)) else { return nil }
        AXUIElementSetMessagingTimeout(menu, 0.1)
        let deadline = ProcessInfo.processInfo.systemUptime + 0.5
        let children = attribute(menu, kAXChildrenAttribute) as? [AXUIElement] ?? []
        var right: CGFloat?
        for child in children.prefix(64) {
            guard !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline else { return nil }
            AXUIElementSetMessagingTimeout(child, 0.1)
            guard let point = point(child), let size = size(child) else { continue }
            right = max(right ?? point.x, point.x + size.width)
        }
        return right
    }

    static func pressItem(pid: pid_t, frame: CGRect) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard let menu = element(attribute(app, kAXExtrasMenuBarAttribute)) else { return false }
        AXUIElementSetMessagingTimeout(menu, 0.1)
        let children = attribute(menu, kAXChildrenAttribute) as? [AXUIElement] ?? []
        let deadline = ProcessInfo.processInfo.systemUptime + 0.5
        for child in children.prefix(64) {
            guard !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline else { return false }
            AXUIElementSetMessagingTimeout(child, 0.1)
            guard let position = point(child), let dimensions = size(child),
                  abs(position.x + dimensions.width / 2 - frame.midX) <= 4,
                  CGRect(origin: position, size: dimensions).intersects(frame) else { continue }
            return AXUIElementPerformAction(child, kAXPressAction as CFString) == .success
        }
        return false
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
    private static func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }
    private static func point(_ element: AXUIElement) -> CGPoint? {
        guard let value = attribute(element, kAXPositionAttribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let ax = unsafeBitCast(value, to: AXValue.self)
        var point = CGPoint.zero
        guard AXValueGetType(ax) == .cgPoint, AXValueGetValue(ax, .cgPoint, &point) else { return nil }
        return point
    }
    private static func size(_ element: AXUIElement) -> CGSize? {
        guard let value = attribute(element, kAXSizeAttribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let ax = unsafeBitCast(value, to: AXValue.self)
        var size = CGSize.zero
        guard AXValueGetType(ax) == .cgSize, AXValueGetValue(ax, .cgSize, &size) else { return nil }
        return size
    }
}
