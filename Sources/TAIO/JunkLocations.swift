import Foundation

/// Discover a bounded set of cache directories. Never descend into an entire
/// profile, container, Application Support tree or home folder looking for junk.
struct JunkLocations: Codable, Sendable {
    var home = FileManager.default.homeDirectoryForCurrentUser
    var temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
    var sharedLibrary = URL(fileURLWithPath: "/Library", isDirectory: true)
    var containers = false
    var downloads = false
    var trash = false
    var developer = true
    var system = true

    struct Plan {
        var roots: [JunkScanner.Root] = []
        var inaccessible = 0
    }

    func discover() throws -> Plan {
        let library = home.appending(path: "Library")
        var plan = Plan()

        // Optional locations are normally absent. Permission failures are
        // distinct from a missing directory and must be visible in the UI.
        func directory(_ url: URL) -> Bool {
            var s = stat()
            guard lstat(url.path, &s) == 0 else {
                if errno != ENOENT && errno != ENOTDIR { plan.inaccessible += 1 }
                return false
            }
            return s.st_mode & S_IFMT == S_IFDIR
        }
        func children(_ base: URL) throws -> [URL] {
            try Task.checkCancellation()
            guard directory(base) else { return [] }
            do {
                return try FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil,
                                                                    options: [.skipsHiddenFiles])
                    .filter(directory)
            } catch {
                plan.inaccessible += 1
                return []
            }
        }
        func add(_ base: URL, _ relative: String, _ kind: JunkKind, owner: String? = nil) {
            var folder = base
            // Check intermediate components too. Containers often contain
            // symlinks that point back into the home directory.
            for part in relative.split(separator: "/") {
                folder.appendPathComponent(String(part), isDirectory: true)
                guard directory(folder) else { return }
            }
            plan.roots.append(.init(url: folder, kind: kind, owner: owner))
        }

        add(library, "Caches", .cache)
        add(library, "Logs", .log)
        if directory(temporary) { plan.roots.append(.init(url: temporary, kind: .temporary)) }
        if system {
            add(sharedLibrary, "Caches", .system)
            add(sharedLibrary, "Logs", .system)
        }
        if downloads { add(home, "Downloads", .installer) }
        if trash { add(home, ".Trash", .trash) }
        if developer {
            add(library, "Developer/Xcode/DerivedData", .developer, owner: "Xcode · DerivedData")
            add(home, ".npm/_cacache", .developer, owner: "npm")
            add(home, ".gradle/caches", .developer, owner: "Gradle")
            for name in ["pip", "uv", "yarn"] { add(home, ".cache/" + name, .developer, owner: name) }
        }

        if containers {
            for base in ["Containers", "Group Containers"] {
                for app in try children(library.appending(path: base)) {
                    try Task.checkCancellation()
                    let prefix = base == "Containers" ? "Data/Library/" : "Library/"
                    add(app, prefix + "Caches", .cache, owner: app.lastPathComponent)
                    add(app, prefix + "Logs", .log, owner: app.lastPathComponent)
                }
            }
        }

        let support = library.appending(path: "Application Support")
        let cacheNames = ["Cache", "Caches", "Code Cache", "GPUCache", "DawnCache", "ShaderCache",
                          "GrShaderCache", "DawnGraphiteCache", "DawnWebGPUCache"]
        for app in try children(support) {
            try Task.checkCancellation()
            for cache in cacheNames { add(app, cache, .cache, owner: app.lastPathComponent) }
            add(app, "Logs", .log, owner: app.lastPathComponent)
        }
        for (relative, owner) in [("Google/Chrome", "Google Chrome"), ("Microsoft Edge", "Microsoft Edge"),
                                  ("BraveSoftware/Brave-Browser", "Brave Browser"), ("Chromium", "Chromium"),
                                  ("Vivaldi", "Vivaldi"), ("Arc/User Data", "Arc")] {
            try Task.checkCancellation()
            let browser = support.appending(path: relative)
            guard directory(browser), browser.resolvingSymlinksInPath().path.caseInsensitiveCompare(browser.path) == .orderedSame else { continue }
            for profile in try children(browser) {
                let name = profile.lastPathComponent
                guard name == "Default" || name == "Guest Profile" || name.hasPrefix("Profile ") else { continue }
                for cache in cacheNames { add(profile, cache, .browser, owner: owner) }
            }
        }
        for app in try children(library.appending(path: "WebKit")) {
            try Task.checkCancellation()
            add(app, "WebsiteData/Default/NetworkCache", .browser, owner: app.lastPathComponent)
        }
        return plan
    }
}

extension JunkScanner {
    struct Root: Sendable {
        let url: URL
        let kind: JunkKind?
        var owner: String? = nil
    }

    struct Scope: Sendable {
        let kind: JunkKind
        let owner: String

        static func knownCache(_ name: String) -> Scope? {
            let folded = name.lowercased()
            switch folded {
            case "com.apple.safari", "com.apple.safari.safebrowsing", "safari", "com.apple.safaritechnologypreview":
                return Scope(kind: .browser, owner: "Safari")
            case "google chrome", "com.google.chrome", "chrome": return Scope(kind: .browser, owner: "Google Chrome")
            case "firefox", "org.mozilla.firefox": return Scope(kind: .browser, owner: "Firefox")
            case "microsoft edge", "com.microsoft.edgemac": return Scope(kind: .browser, owner: "Microsoft Edge")
            case "bravesoftware", "brave browser", "com.brave.browser": return Scope(kind: .browser, owner: "Brave Browser")
            case "chromium", "arc", "vivaldi": return Scope(kind: .browser, owner: name)
            case "pip", "homebrew", "cocoapods", "yarn", "go-build", "org.swift.swiftpm", "com.apple.dt.xcode":
                return Scope(kind: .developer, owner: name)
            default: return nil
            }
        }
    }
}
