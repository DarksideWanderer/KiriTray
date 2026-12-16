import Foundation

/// Finder copies menu items across processes. Keep request payloads in the extension,
/// keyed by the scalar tag that survives the copy, rather than representedObject.
final class FinderMenuActionRegistry {
    private let lock = NSLock()
    private var nextTag = 1
    private var requests: [Int: FinderMenuRequest] = [:]
    private var menus: [[Int]] = []
    private let retainedMenuCount: Int

    init(retainedMenuCount: Int = 16) { self.retainedMenuCount = max(1, retainedMenuCount) }

    func register(_ values: [FinderMenuRequest]) -> [Int] {
        lock.lock(); defer { lock.unlock() }
        let tags = values.map { value -> Int in
            let tag = nextTag
            nextTag += 1
            requests[tag] = value
            return tag
        }
        menus.append(tags)
        while menus.count > retainedMenuCount {
            for tag in menus.removeFirst() { requests[tag] = nil }
        }
        return tags
    }

    func request(for tag: Int) -> FinderMenuRequest? {
        lock.lock(); defer { lock.unlock() }
        return requests[tag]
    }
}

struct FinderMenuConfiguration: Codable, Equatable {
    static let suite = "com.darkside.TAIO"
    static let key = "FinderMenuConfiguration.v1"
    var token: String
    var roots: [String]
    var directories: [Directory]
    var language: String? = nil
    struct Directory: Codable, Equatable { let id: String; let name: String; let path: String }

    // A watch on /Volumes does not necessarily cross a filesystem boundary.
    // Register mounted volumes separately, without resolving links or walking
    // the disk. Explicit folder grants are independent of the volume switch.
    func watchedDirectories(mounts: [URL]) -> Set<URL> {
        var watched = Set(roots.map { URL(fileURLWithPath: $0, isDirectory: true) })
        guard roots.contains("/Volumes") else { return watched }
        for mount in mounts where mount.isFileURL {
            let parts = mount.pathComponents
            guard parts.count == 3, parts[1] == "Volumes", !parts[2].hasPrefix(".") else { continue }
            watched.insert(URL(fileURLWithPath: mount.path, isDirectory: true))
        }
        return watched
    }
}

struct FinderMenuRequest: Codable {
    static let maximumSelection = 128
    static let scheme = "kiritray"

    static func isCallback(_ url: URL) -> Bool {
        // Older Finder extensions can still target the host explicitly during
        // an upgrade. Only register the new scheme with Launch Services.
        (url.scheme == scheme || url.scheme == "taio") && url.host == "finder"
    }
    var token: String
    var action: String
    var parameter: String?
    var directory: String
    var selected: [String]

    static let actions: Set<String> = ["compress", "newFile", "openCommon", "screenshot", "copyPath", "addCommon", "showHidden", "hideHidden", "toggleHidden", "terminal", "scan", "settings", "sendCopy", "sendMove"]
    func validated(token expected: String) throws -> FinderMenuRequest {
        guard (action != "compress" || (!selected.isEmpty && ["zip", "tar.gz"].contains(parameter ?? ""))),
              token == expected, Self.actions.contains(action), selected.count <= Self.maximumSelection,
              directory.hasPrefix("/"), !directory.contains("\0"),
              selected.allSatisfy({ $0.hasPrefix("/") && !$0.contains("\0") }) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        return self
    }
    var callbackURL: URL? {
        guard let data = try? JSONEncoder().encode(self), data.count <= 48_000 else { return nil }
        var parts = URLComponents()
        parts.scheme = Self.scheme
        parts.host = "finder"
        parts.queryItems = [URLQueryItem(name: "request", value: data.base64EncodedString())]
        return parts.url
    }
    static func decode(_ url: URL, token: String) throws -> FinderMenuRequest {
        guard isCallback(url), url.absoluteString.count <= 70_000,
              let text = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "request" })?.value,
              let data = Data(base64Encoded: text) else { throw CocoaError(.fileReadCorruptFile) }
        return try JSONDecoder().decode(Self.self, from: data).validated(token: token)
    }
}
