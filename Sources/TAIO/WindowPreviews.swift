import AppKit
import ScreenCaptureKit

/// Small, memory-only snapshots. No stream, disk writes, or idle capture timer.
@MainActor
final class WindowPreviews {
    static let shared = WindowPreviews()
    private final class Entry: NSObject {
        let image: NSImage
        let date = ContinuousClock.now
        init(_ image: NSImage) { self.image = image }
    }
    private struct Request {
        let windowID: CGWindowID
        let pid: pid_t
        var clients: [UUID: CheckedContinuation<NSImage?, Never>] = [:]
    }
    typealias Reader = @MainActor (CGWindowID, pid_t) async -> CGImage?
    private let cache = NSCache<NSString, Entry>()
    private let lifetime: Duration
    private let reader: Reader?
    private let allowed: () -> Bool
    private var cacheExpiry: Task<Void, Never>?
    private var requests: [String: Request] = [:]
    private var queue: [String] = []
    private var active = Set<String>()
    private var contentTask: Task<SCShareableContent?, Never>?
    private var contentExpiry: Task<Void, Never>?
    private var contentDate = Date.distantPast

    init(lifetime: Duration = .seconds(10), allowed: @escaping () -> Bool = CGPreflightScreenCaptureAccess,
         reader: Reader? = nil) {
        self.lifetime = lifetime
        self.allowed = allowed
        self.reader = reader
        cache.countLimit = 32
        cache.totalCostLimit = 16 * 1_024 * 1_024
    }

    func cachedImage(windowID: CGWindowID, pid: pid_t) -> NSImage? {
        guard let entry = cache.object(forKey: "\(pid):\(windowID)" as NSString),
              entry.date.duration(to: .now) < lifetime else { return nil }
        return entry.image
    }

    func image(windowID: CGWindowID, pid: pid_t) async -> NSImage? {
        guard !Task.isCancelled else { return nil }
        guard allowed() else { discardPreviews(); return nil }
        if let image = cachedImage(windowID: windowID, pid: pid) { return image }
        let key = "\(pid):\(windowID)"
        let client = UUID()
        let value = await withTaskCancellationHandler {
            await withCheckedContinuation { reply in
                if requests[key] == nil {
                    requests[key] = Request(windowID: windowID, pid: pid)
                    queue.append(key)
                }
                requests[key]?.clients[client] = reply
                startNext()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.remove(client, from: key) }
        }
        return Task.isCancelled ? nil : value
    }

    private func remove(_ client: UUID, from key: String) {
        guard let reply = requests[key]?.clients.removeValue(forKey: client) else { return }
        reply.resume(returning: nil)
        if requests[key]?.clients.isEmpty == true, !active.contains(key) {
            queue.removeAll { $0 == key }
            requests[key] = nil
        }
    }

    // A completion frees a slot. Never poll for one or start a separate capture
    // when iDock and iTab ask for the same window at the same time.
    private func startNext() {
        while active.count < 2, !queue.isEmpty {
            let key = queue.removeFirst()
            guard let request = requests[key] else { continue }
            let id = request.windowID, pid = request.pid
            active.insert(key)
            Task {
                let frame: CGImage?
                if requests[key]?.clients.isEmpty != false { frame = nil }
                else if let reader { frame = await reader(id, pid) }
                else { frame = await capture(windowID: id, pid: pid) }
                finish(key, frame: frame)
            }
        }
    }

    private func discardPreviews() {
        cacheExpiry?.cancel()
        cacheExpiry = nil
        cache.removeAllObjects()
        contentTask?.cancel()
        contentTask = nil
        contentExpiry?.cancel()
        contentExpiry = nil
        for key in queue {
            guard let request = requests.removeValue(forKey: key) else { continue }
            for client in request.clients.values { client.resume(returning: nil) }
        }
        queue.removeAll()
    }

    private func finish(_ key: String, frame: CGImage?) {
        active.remove(key)
        defer { startNext() }
        guard let request = requests.removeValue(forKey: key), !request.clients.isEmpty else { return }
        guard allowed() else {
            discardPreviews()
            for client in request.clients.values { client.resume(returning: nil) }
            return
        }
        let image = frame.map { NSImage(cgImage: $0, size: .zero) }
        if let image, let frame {
            cache.setObject(Entry(image), forKey: key as NSString, cost: frame.bytesPerRow * frame.height)
            // Discard stale frames after the last batch, even with no memory pressure.
            cacheExpiry?.cancel()
            cacheExpiry = Task { [weak self, lifetime] in
                do { try await Task.sleep(for: lifetime) } catch { return }
                guard !Task.isCancelled else { return }
                self?.cache.removeAllObjects()
                self?.cacheExpiry = nil
            }
        }
        for reply in request.clients.values { reply.resume(returning: image) }
    }

    private func capture(windowID: CGWindowID, pid: pid_t) async -> CGImage? {
        if contentTask == nil || Date().timeIntervalSince(contentDate) > 2 {
            contentDate = Date()
            contentTask = Task { try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) }
            // A completed task also retains its result. Drop the full
            // window inventory even if no further preview is requested.
            contentExpiry?.cancel()
            contentExpiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                self?.contentTask = nil
            }
        }
        guard let content = await contentTask?.value,
              let window = content.windows.first(where: { $0.windowID == windowID && $0.owningApplication?.processID == pid }) else { return nil }
        let scale = min(480 / max(window.frame.width, 1), 280 / max(window.frame.height, 1))
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int(window.frame.width * scale))
        configuration.height = max(1, Int(window.frame.height * scale))
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        guard let cgImage = try? await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration) else { return nil }
        return cgImage
    }
}

enum WindowDesktopScope {
    static func visibleIDs() -> Set<CGWindowID> {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return Set(windows.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
    }
    static func allows(_ id: CGWindowID?, currentDesktopOnly: Bool, visibleIDs: Set<CGWindowID>) -> Bool {
        !currentDesktopOnly || id.map { visibleIDs.contains($0) } == true
    }
}
