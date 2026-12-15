import AppKit

@MainActor
final class ScreenshotSaveLocation: ObservableObject {
    @Published private(set) var directory: URL?
    @Published var errorMessage: String?
    private let defaults: UserDefaults
    private let key = "TAIO.capture.longSaveDirectory"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: key) {
            var stale = false
            do {
                let url = try URL(resolvingBookmarkData: data, options: [.withSecurityScope], bookmarkDataIsStale: &stale)
                directory = url
                if stale { try setDirectory(url) }
            } catch { errorMessage = "截图保存目录已失效，请重新选择。" }
        }
    }
    // Keep the previous long-capture bookmark. A broken user choice must
    // never silently send a confidential capture to a different folder.
    var usesDefault: Bool { defaults.object(forKey: key) == nil }
    var destination: URL? { usesDefault ? ScreenshotExport.defaultDirectory : directory }
    var displayPath: String {
        destination.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "目录失效，请重新选择"
    }

    func showInFinder() {
        guard let destination else { errorMessage = "请选择可用的截图目录。"; return }
        do {
            try ScreenshotExport.prepare(destination)
            if !NSWorkspace.shared.open(destination) { errorMessage = "无法打开截图目录，请重新选择。" }
        } catch { errorMessage = error.localizedDescription }
    }

    func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择截图保存目录"; panel.prompt = "使用此目录"
        panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false; panel.canCreateDirectories = true
        panel.directoryURL = directory
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try setDirectory(url) } catch { errorMessage = "无法记住保存目录：\(error.localizedDescription)" }
    }
    func setDirectory(_ url: URL?) throws {
        guard let url else { defaults.removeObject(forKey: key); directory = nil; errorMessage = nil; return }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CaptureError.message("保存位置不是可用目录。")
        }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let data = try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        defaults.set(data, forKey: key); directory = url; errorMessage = nil
    }
}

enum ScreenshotExport {
    static let defaultDirectory = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
        .appending(path: "TAIO", directoryHint: .isDirectory)
    static let legacyDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appending(path: "TAIO/Captures", directoryHint: .isDirectory)
    static let missingDirectoryMessage = "保存目录不可用，请重新选择目录或按 Enter 复制。"

    @MainActor static func deliver(_ data: Data, saving: Bool, directory: URL?, prefix: String,
                                   pasteboard: NSPasteboard = .general) async throws -> URL? {
        try Task.checkCancellation()
        if !saving {
            pasteboard.clearContents()
            guard pasteboard.setData(data, forType: .png) else { throw CaptureError.message("复制失败，请在截图预览中重试。") }
            return nil
        }
        return try await BackgroundWork.run {
            let stamp = Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true))
                .replacingOccurrences(of: ":", with: "-")
            let name = "\(prefix)-\(stamp)-\(UUID().uuidString.prefix(5)).png"
            return try save(data, directory: directory, filename: name)
        }
    }

    static func prepare(_ directory: URL) throws {
        if directory.standardizedFileURL == defaultDirectory.standardizedFileURL {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CaptureError.message("保存目录不可用，请重新选择。")
        }
    }
    static func save(_ data: Data, directory: URL?, filename: String = "LongScreenshot-\(UUID().uuidString).png") throws -> URL {
        guard let directory else { throw CaptureError.message(missingDirectoryMessage) }
        let accessing = directory.startAccessingSecurityScopedResource()
        defer { if accessing { directory.stopAccessingSecurityScopedResource() } }
        try prepare(directory)
        guard filename == URL(fileURLWithPath: filename).lastPathComponent, !filename.isEmpty else { throw CaptureError.message("文件名无效。") }
        let url = directory.appendingPathComponent(filename)
        try data.write(to: url, options: .withoutOverwriting)
        return url
    }
}
