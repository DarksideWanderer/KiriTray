import AppKit
import Darwin

/// A menu window can outlive the application bundle that created it.
/// This check only affects the current inventory, never the saved layout.
struct MenuBarOwnerFilter {
    enum Status {
        case present, removed, unregistered
    }

    private var cache: [pid_t: Status] = [:]
    private var expires: ContinuousClock.Instant?

    // Layout readbacks can run several times per gesture. Share the lookup
    // across a burst, but recheck a running app after uninstall or restore.
    mutating func beginRefresh(now: ContinuousClock.Instant = .now) {
        if let expires, now < expires { return }
        cache.removeAll(keepingCapacity: true)
        expires = now + .seconds(1)
    }

    mutating func includes(_ pid: pid_t, hasLiveWindow: Bool,
                           resolve: (pid_t) -> Status = MenuBarOwnerFilter.status) -> Bool {
        let status: Status
        if let cached = cache[pid] {
            status = cached
        } else {
            status = resolve(pid)
            cache[pid] = status
        }
        switch status {
        case .present: return true
        case .removed: return false
        // Some helpers have no Launch Services record. A live WindowServer
        // entry is sufficient evidence for them, a cached AX entry is not.
        case .unregistered: return hasLiveWindow
        }
    }

    static func status(_ pid: pid_t) -> Status {
        guard let application = NSRunningApplication(processIdentifier: pid) else { return .unregistered }
        guard !application.isTerminated else { return .removed }
        return status(bundle: application.bundleURL, executable: application.executableURL)
    }

    static func status(bundle: URL?, executable: URL?) -> Status {
        guard let url = bundle ?? executable, url.isFileURL else { return .present }
        let path = url.path
        if path.contains("/.Trash/") || path.contains("/.Trashes/") { return .removed }
        guard path.hasSuffix(".app") || path.contains(".app/") else { return .present }
        // Only a definite missing path counts. A privacy denial or a transient
        // I/O failure is not evidence of an uninstall.
        guard access(path, F_OK) != 0 else { return .present }
        return errno == ENOENT || errno == ENOTDIR ? .removed : .present
    }
}
