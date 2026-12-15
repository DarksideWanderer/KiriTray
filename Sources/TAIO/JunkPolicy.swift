import AppKit

/// Discovery and removal have different rules. An entry can contribute to
/// reported space without being eligible for selection.
enum JunkPolicy {
    static func runningOwners() -> Set<String>? {
        var owners = Set<String>()
        for app in NSWorkspace.shared.runningApplications {
            if app.bundleIdentifier == "com.microsoft.VSCode" { owners.insert("code") }
            if app.bundleIdentifier == "com.apple.dt.Xcode" { owners.insert("xcode · deriveddata") }
            for value in [app.bundleIdentifier, app.localizedName, app.executableURL?.lastPathComponent,
                          app.bundleURL?.deletingPathExtension().lastPathComponent] {
                if let value {
                    owners.insert(value.lowercased())
                    if let alias = JunkScanner.Scope.knownCache(value) { owners.insert(alias.owner.lowercased()) }
                }
            }
        }
        // A restricted session can return no processes, not even TAIO.
        // Treat that as an unavailable inventory, never as permission to clean.
        return owners.isEmpty ? nil : owners
    }

    static let systemFolders: Set<String> = ["system", "library", "private", "var", "bin", "sbin", "usr", "applications"]

    static func protectedCustomRoot(_ url: URL) -> Bool {
        let components = url.pathComponents.dropFirst().map { $0.lowercased() }
        if let base = components.first, systemFolders.contains(base) {
            let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
            if url.path != temporary && !url.path.hasPrefix(temporary + "/") { return true }
        }
        return components.contains { $0.hasPrefix(".") || isPackage($0) || privateDirectories.contains($0) }
    }

    static func customKind(_ name: String) -> JunkKind? {
        if name.hasSuffix(".tmp") || name.hasSuffix(".temp") { return .temporary }
        if name.hasSuffix(".log") { return .log }
        guard let dot = name.lastIndex(of: "."), name[..<dot].hasSuffix(".log") else { return nil }
        let suffix = name[name.index(after: dot)...]
        return ["gz", "xz", "bz2"].contains(suffix) ||
            (!suffix.isEmpty && suffix.utf8.allSatisfy { (48...57).contains($0) }) ? .log : nil
    }

    static let privateDirectories: Set<String> = [
        "cookies", "network", "passwords", "login data", "logins", "keychains", "sessions",
        "session storage", "local storage", "indexeddb", "databases", "webstorage", "service worker",
        "extensions", "profiles", "credentials", "bookmarks", "history", "autosave information",
        "archives", "sourcepackages", "checkouts", "repositories", "userdata", "user data", ".git"
    ]

    static func sensitive(_ name: String) -> Bool {
        if name.hasPrefix(".") || privateDirectories.contains(name) { return true }
        if name.hasPrefix("cookies") || name.hasPrefix("login data") || name.hasPrefix("history-")
            || name.hasPrefix("bookmarks") || name.hasPrefix("preferences") || name.hasPrefix("secure preferences")
            || name.hasPrefix("singleton") || name.contains("keychain") { return true }
        if name.hasSuffix("-wal") || name.hasSuffix("-shm") || name.hasSuffix("-journal") { return true }
        guard let dot = name.lastIndex(of: ".") else { return false }
        return sensitiveExtensions.contains(String(name[name.index(after: dot)...]))
    }

    private static let sensitiveExtensions: Set<String> = [
        "db", "sqlite", "sqlite3", "ldb", "lock", "plist", "pem", "key", "p12", "kdbx", "password",
        "doc", "docx", "ppt", "pptx", "xls", "xlsx", "pdf", "pages", "numbers", "keynote", "md",
        "swift", "py", "cpp", "c", "rs", "sh", "json", "yaml", "toml", "conf", "ini", "download",
        "part", "partial", "crdownload", "ipa", "app", "mobileprovision",
        "sqlite-wal", "sqlite-shm", "db3", "realm", "dylib", "zip", "rar", "7z", "tar", "iso"
    ]

    static func isPackage(_ name: String) -> Bool {
        guard let dot = name.lastIndex(of: ".") else { return false }
        return packageExtensions.contains(String(name[name.index(after: dot)...]))
    }

    private static let packageExtensions: Set<String> = [
        "app", "appex", "bundle", "framework", "plugin", "kext", "pkg", "mpkg", "rtfd", "photoslibrary",
        "xcodeproj", "xcworkspace", "xcarchive", "playground", "sparsebundle", "pages", "numbers", "key",
        "download", "photolibrary", "vst", "component", "dsym", "vmwarevm", "pvm"
    ]

    static func packageDirectory(_ name: String, path: String) -> Bool {
        guard name.contains(".") else { return false }
        if isPackage(name) { return true }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        return (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
    }

    static func reason(kind: JunkKind, name: String, age: TimeInterval, custom: Bool,
                       blocked: JunkReason?, running: Bool) -> JunkReason {
        if kind == .trash || kind == .system { return .readOnly }
        if let blocked { return blocked }
        if running { return .running }
        if sensitive(name) { return .sensitive }
        if kind != .installer && (name.hasSuffix(".dmg") || name.hasSuffix(".pkg")) { return .sensitive }
        if age < 86_400 { return .recent }
        if custom || age < 7 * 86_400 { return .manual }
        switch kind {
        case .cache, .browser: return .stale
        case .log: return customKind(name) == .log ? .stale : .manual
        default: return .manual
        }
    }
}
