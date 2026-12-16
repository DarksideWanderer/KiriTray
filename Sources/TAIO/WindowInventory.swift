import AppKit
import ApplicationServices

/// iTab and iDock share the same list, before sorting, counting or requesting thumbnails.
enum SwitchableWindows {
    typealias Entry = (window: ITabWindow, isDialog: Bool)

    static func forApplication(_ entries: [Entry],
                               frame: (pid_t, CGWindowID) -> CGRect? = windowFrame) -> [ITabWindow] {
        guard entries.count > 1 else { return entries.map(\.window) }
        var indexByNumber: [CGWindowID: Int] = [:]
        var unique: [Entry] = []
        for entry in entries {
            if let number = entry.window.number {
                if let index = indexByNumber[number] {
                    // AX can expose a generic alias before the titled document.
                    if unique[index].window.title == "Window", entry.window.title != "Window" {
                        unique[index] = entry
                    }
                    continue
                }
                indexByNumber[number] = unique.count
            }
            unique.append(entry)
        }
        guard unique.count > 1 else { return unique.map(\.window) }
        // Code exposes its title-bar controls as a 52 × 20 AXDialog. A real
        // dialog can also be named "Window", so verify the containing editor
        // and the position within its title bar before excluding anything.
        var frames = [CGWindowID: CGRect]()
        func bounds(_ item: ITabWindow) -> CGRect {
            guard let id = item.number else { return .null }
            if let cached = frames[id] { return cached }
            let rect = frame(item.pid, id) ?? .null
            frames[id] = rect
            return rect
        }
        return unique.compactMap { entry -> ITabWindow? in
            let item = entry.window
            guard item.title == "Window" else { return item }
            let control = bounds(item)
            guard (32...96).contains(control.width), (12...32).contains(control.height) else { return item }
            let attached = unique.contains { other in
                guard !other.isDialog, other.window.pid == item.pid, other.window.number != item.number else { return false }
                let parent = bounds(other.window)
                // WindowServer coordinates start at the upper-left, also on secondary displays.
                return parent.width >= 160 && parent.height >= 80 && parent.contains(control)
                    && control.minX - parent.minX <= 48 && control.minY - parent.minY <= 32
            }
            return attached ? nil : item
        }
    }

    private static func windowFrame(pid: pid_t, number: CGWindowID) -> CGRect? {
        guard let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, number) as? [[String: Any]],
              let row = rows.first, row[kCGWindowOwnerPID as String] as? pid_t == pid,
              let bounds = row[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: bounds)
    }
}

/// AX references belong to one process. Return stable window numbers and
/// resolve a fresh element in the host only when the user activates a window.
struct WindowInventory: Codable, Sendable {
    let pid: pid_t
    let app: String
    let title: String
    let number: CGWindowID

    var window: ITabWindow {
        ITabWindow(id: "window:\(pid):\(number)", pid: pid, app: app, title: title,
                   number: number, element: nil)
    }

    static func tab(host: pid_t) -> [WindowInventory]? {
        let windows = ITabScanner().scan(excluding: host)
        // Numberless windows require a local AX reference for activation.
        guard !windows.isEmpty, windows.allSatisfy({ $0.number != nil }) else { return nil }
        return windows.compactMap { item in
            item.number.map { WindowInventory(pid: item.pid, app: item.app, title: item.title, number: $0) }
        }
    }

    static func dock(_ targetPID: pid_t?, host: pid_t, scanner: ITabScanner) -> [ManagedWindow] {
        func attribute(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(e, key as CFString, &value) == .success else { return nil }
            return value
        }
        return scanner.scan(only: targetPID, excluding: host).compactMap { item -> ManagedWindow? in
            guard let element = item.element, let id = item.number else { return nil }
            var point = CGPoint.zero, size = CGSize(width: 480, height: 300)
            if let value = attribute(element, kAXPositionAttribute), CFGetTypeID(value) == AXValueGetTypeID() {
                AXValueGetValue(unsafeBitCast(value, to: AXValue.self), .cgPoint, &point)
            }
            if let value = attribute(element, kAXSizeAttribute), CFGetTypeID(value) == AXValueGetTypeID() {
                AXValueGetValue(unsafeBitCast(value, to: AXValue.self), .cgSize, &size)
            }
            return ManagedWindow(id: id, applicationPID: item.pid, applicationName: item.app,
                bundleIdentifier: NSRunningApplication(processIdentifier: item.pid)?.bundleIdentifier,
                title: item.title, frame: CGRect(origin: point, size: size), isOnScreen: false)
        }
    }
}

/// A local build may only have an Accessibility grant for the main app.
/// Keep existing serial readers for that case, without prompting or
/// silently repeating a timed-out RPC inside the host.
@MainActor
enum AXWorker {
    struct Reply<T: Codable & Sendable>: Codable, Sendable {
        let authorized: Bool
        let value: T?
    }

    private static var denied = Set<WorkerRole>()
    static func read<T: Codable & Sendable>(_ request: WorkerRequest) async throws -> T? {
        guard !denied.contains(request.role), WorkerRequest.usesServices else { return nil }
        let result: Reply<T> = try await request.call(limit: .seconds(4))
        if !result.authorized {
            denied.insert(request.role)
            WorkerSupervisor.shared.useHost(request.role)
        }
        return result.value
    }
}
