import Foundation

/// Public name only. Keep the existing bundle IDs, preferences and internal
/// storage paths so an upgrade can reuse grants, bookmarks and user data.
enum AppIdentity {
    static let name = "KiriTray"

    /// Leave existing captures in place and keep using the same directory.
    static func mediaFolder(in parent: URL) -> URL {
        let current = parent.appending(path: name, directoryHint: .isDirectory)
        let previous = parent.appending(path: "TAIO", directoryHint: .isDirectory)
        var directory: ObjCBool = false
        guard !FileManager.default.fileExists(atPath: current.path),
              FileManager.default.fileExists(atPath: previous.path, isDirectory: &directory),
              directory.boolValue else { return current }
        return previous
    }
}
