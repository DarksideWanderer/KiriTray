import AppKit
import CryptoKit
import ScreenCaptureKit

struct MenuBarIconSnapshot: Sendable {
    let image: CGImage
    let logicalSize: CGSize
    let fingerprint: Data

    init(image: CGImage, logicalSize: CGSize) {
        self.image = image
        self.logicalSize = logicalSize
        var hash = SHA256()
        hash.update(data: Data("\(image.width):\(image.height):\(image.bytesPerRow):\(image.bitmapInfo.rawValue):\(logicalSize)".utf8))
        if let pixels = image.dataProvider?.data { hash.update(data: pixels as Data) }
        fingerprint = Data(hash.finalize())
    }

    @MainActor func makeImage() -> NSImage { NSImage(cgImage: image, size: logicalSize) }
}

enum LegacyWindowImageCapture {
    typealias Function = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    static let function: Function? = {
        guard let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
              let symbol = dlsym(handle, "CGWindowListCreateImage") else { return nil }
        return unsafeBitCast(symbol, to: Function.self)
    }()

    static func snapshot(for windowID: CGWindowID, logicalSize: CGSize) -> MenuBarIconSnapshot? {
        guard let function else { return nil }
        let options = CGWindowListOption.optionIncludingWindow.rawValue
        let imageOptions = CGWindowImageOption.boundsIgnoreFraming.rawValue | CGWindowImageOption.bestResolution.rawValue
        guard let image = function(.null, options, windowID, imageOptions)?.takeRetainedValue() else { return nil }
        return trimmedSnapshot(image, logicalSize: logicalSize)
    }

    static func trimmed(_ image: CGImage, logicalSize: CGSize) -> NSImage {
        let snapshot = trimmedSnapshot(image, logicalSize: logicalSize)
        return NSImage(cgImage: snapshot.image, size: snapshot.logicalSize)
    }

    static func trimmedSnapshot(_ image: CGImage, logicalSize: CGSize) -> MenuBarIconSnapshot {
        // Materialize the capture once. NSBitmapImageRep.colorAt can ask a lazy
        // WindowServer-backed provider to decode/copy again for every pixel.
        let width = image.width, height = image.height
        guard let bitmap = CGContext(data: nil, width: width, height: height,
                                     bitsPerComponent: 8, bytesPerRow: width * 4,
                                     space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = bitmap.data?.assumingMemoryBound(to: UInt8.self) else {
            return MenuBarIconSnapshot(image: image, logicalSize: logicalSize)
        }
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1
        for y in 0..<height {
            for x in 0..<width {
                guard pixels[y * bitmap.bytesPerRow + x * 4 + 3] > 7 else { continue }
                minX = min(minX, x); minY = min(minY, y)
                maxX = max(maxX, x); maxY = max(maxY, y)
            }
        }
        let decoded = bitmap.makeImage() ?? image
        guard maxX >= minX, maxY >= minY, let cropped = decoded.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)) else {
            return MenuBarIconSnapshot(image: decoded, logicalSize: logicalSize)
        }
        return MenuBarIconSnapshot(image: cropped, logicalSize: CGSize(width: CGFloat(cropped.width) * logicalSize.width / CGFloat(image.width), height: CGFloat(cropped.height) * logicalSize.height / CGFloat(image.height)))
    }
}

/// Keep only the images needed by the visible surface. Resolve a window by its
/// owner and number, never by the nearest rectangle on a different application.
@MainActor
final class MenuBarIconCapture {
    struct Target: Equatable, Sendable {
        let pid: pid_t
        let window: CGWindowID
        let size: CGSize
    }

    typealias DirectReader = @MainActor (Target) async -> MenuBarIconSnapshot?
    private var active: [String: Target] = [:]
    private var capturedAt: [String: ContinuousClock.Instant] = [:]
    private let clock: () -> ContinuousClock.Instant
    private let directReader: DirectReader
    var isCapturing: Bool { worker != nil }
    private var images: [String: NSImage] = [:]
    private var hashes: [String: Data] = [:]
    private var written: [String: Date] = [:]
    private var worker: Task<Void, Never>?
    private var pendingRefresh: (([String: NSImage]) -> Void)?
    private let directory: URL?
    private let captureAllowed: () -> Bool
    private let queue = DispatchQueue(label: "TAIO.iBar.iconCache", qos: .utility)

    init(directory: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appending(path: "TAIO/MenuBarIcons-v2"), captureAllowed: @escaping () -> Bool = CGPreflightScreenCaptureAccess,
         clock: @escaping () -> ContinuousClock.Instant = { .now },
         directReader: @escaping DirectReader = { target in
             await Task.detached(priority: .utility) {
                 LegacyWindowImageCapture.snapshot(for: target.window, logicalSize: target.size)
             }.value
         }) {
        self.clock = clock
        self.directReader = directReader
        self.directory = directory
        self.captureAllowed = captureAllowed
    }

    func cancel() {
        worker?.cancel()
        worker = nil
        pendingRefresh = nil
        capturedAt.removeAll()
        active.removeAll()
        images.removeAll()
        hashes.removeAll()
    }

    func update(_ items: [ManagedMenuBarItem], publish: @escaping ([String: NSImage]) -> Void) {
        let targets = Dictionary(items.compactMap { item -> (String, Target)? in
            guard let id = item.windowID, let size = item.size, size.width > 0, size.height > 0,
                  size.width <= 600, size.height <= 64 else { return nil }
            return (item.id, Target(pid: item.ownerPID, window: id, size: size))
        }, uniquingKeysWith: { first, _ in first })
        guard !targets.isEmpty, captureAllowed() else {
            if !active.isEmpty || !images.isEmpty { cancel() }
            publish([:])
            return
        }
        if active != targets {
            capturedAt = capturedAt.filter { active[$0.key] == targets[$0.key] }
            images = images.filter { active[$0.key] == targets[$0.key] }
            hashes = hashes.filter { active[$0.key] == targets[$0.key] }
            written = written.filter { targets[$0.key] != nil }
            for id in targets.keys where active[id] == nil {
                guard let directory else { break }
                let url = Self.url(for: id, in: directory)
                if let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                   let bitmap = NSBitmapImageRep(data: data), bitmap.pixelsWide <= 2400,
                   bitmap.pixelsHigh <= 256, let cg = bitmap.cgImage {
                    images[id] = NSImage(cgImage: cg, size: bitmap.size)
                }
            }
            active = targets
            if worker != nil { pendingRefresh = publish }
            publish(images)
        }
        refresh(publish: publish)
    }

    private func refresh(publish: @escaping ([String: NSImage]) -> Void) {
        guard worker == nil else { return }
        let targets = active
        // Geometry and visibility changes can arrive in bursts. Keep the
        // regular 2s panel and 5s inspector refreshes, retry failed reads.
        let now = clock()
        let due = targets.filter { id, _ in
            guard let date = capturedAt[id] else { return true }
            return date.duration(to: now) >= .milliseconds(750)
        }
        guard !due.isEmpty else { return }
        let scale = NSScreen.screens.first?.backingScaleFactor ?? 2
        worker = Task { [weak self, directReader] in
            defer {
                // A cancelled generation must not clear the reopened panel's worker.
                if let self, !Task.isCancelled {
                    self.worker = nil
                    if let next = self.pendingRefresh {
                        self.pendingRefresh = nil
                        self.refresh(publish: next)
                    }
                }
            }
            var windows: [SCWindow]?
            var changed: [String: MenuBarIconSnapshot] = [:]
            for (id, target) in due {
                guard !Task.isCancelled else { return }
                guard self?.active[id] == target else { continue }
                let direct = await directReader(target)
                guard !Task.isCancelled else { return }
                let snapshot: MenuBarIconSnapshot
                if let direct {
                    snapshot = direct
                } else {
                    if windows == nil {
                        windows = (try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false))?.windows ?? []
                    }
                    guard !Task.isCancelled, let window = windows?.first(where: {
                        $0.windowID == target.window && $0.owningApplication?.processID == target.pid
                    }) else { continue }
                    let configuration = SCStreamConfiguration()
                    configuration.width = max(2, Int(target.size.width * scale))
                    configuration.height = max(2, Int(target.size.height * scale))
                    configuration.showsCursor = false
                    guard let image = try? await SCScreenshotManager.captureImage(
                        contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration
                    ) else { continue }
                    snapshot = await Task.detached(priority: .utility) {
                        LegacyWindowImageCapture.trimmedSnapshot(image, logicalSize: target.size)
                    }.value
                }
                guard let self, !Task.isCancelled, self.active[id] == target else { continue }
                self.capturedAt[id] = self.clock()
                if self.hashes[id] != snapshot.fingerprint { changed[id] = snapshot }
            }
            guard let self, !Task.isCancelled else { return }
            guard self.captureAllowed() else {
                let notify = self.pendingRefresh ?? publish
                self.cancel()
                notify([:])
                return
            }
            let valid = changed.filter { self.active[$0.key] == targets[$0.key] }
            guard !valid.isEmpty else { return }
            for (id, snapshot) in valid {
                self.images[id] = snapshot.makeImage()
                self.hashes[id] = snapshot.fingerprint
            }
            (self.pendingRefresh ?? publish)(self.images)
            self.writeChanges(valid)
        }
    }

    nonisolated private static func url(for id: String, in directory: URL) -> URL {
        let name = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: name + ".tiff")
    }

    private func writeChanges(_ changes: [String: MenuBarIconSnapshot]) {
        guard let directory else { return }
        let now = Date()
        let pending = changes.filter { now.timeIntervalSince(written[$0.key] ?? .distantPast) >= 30 }
        guard !pending.isEmpty else { return }
        for id in pending.keys { written[id] = now }
        queue.async { [directory] in
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for (id, snapshot) in pending {
                let bitmap = NSBitmapImageRep(cgImage: snapshot.image)
                bitmap.size = snapshot.logicalSize
                try? bitmap.tiffRepresentation?.write(to: Self.url(for: id, in: directory), options: .atomic)
            }
        }
    }
}
