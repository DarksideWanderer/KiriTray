import Foundation
import Darwin

/// The privileged helper sends codes over the lease or stderr. Only the
/// unprivileged app loads user-facing translations.
public enum PowerIssue: String, CaseIterable, Sendable {
    case leaseOpen = "power.issue.leaseOpen"
    case leasePermissions = "power.issue.leasePermissions"
    case alreadyDisabled = "power.issue.alreadyDisabled"
    case rejected = "power.issue.rejected"
    case retry = "power.issue.retry"
    case read = "power.issue.read"
    case command = "power.issue.command"
    case journalOpen = "power.issue.journalOpen"
    case journalPermissions = "power.issue.journalPermissions"
    case journalSave = "power.issue.journalSave"
    case journalCleanup = "power.issue.journalCleanup"
    case journalRead = "power.issue.journalRead"
    case admin = "power.issue.admin"
    case invalid = "power.issue.invalid"
    case duplicate = "power.issue.duplicate"
    case interrupted = "power.issue.interrupted"
    case ended = "power.issue.ended"
    case permissions = "power.issue.permissions"
    case expired = "power.issue.expired"
    case recover = "power.issue.recover"
}

public enum PowerLeaseError: Error, LocalizedError {
    case message(String)
    public var errorDescription: String? {
        switch self { case .message(let message): return message }
    }
}

/// A user-owned, single-link file is the only input accepted by the root session.
/// Keep its descriptor open: replacing the pathname cannot redirect root writes.
public final class PowerLeaseFile {
    public let descriptor: Int32
    public init(path: String, owner: uid_t, create: Bool = false) throws {
        let fd = open(path, O_RDWR | O_NOFOLLOW | O_CLOEXEC | (create ? O_CREAT | O_EXCL : 0), 0o600)
        guard fd >= 0 else { throw PowerLeaseError.message(PowerIssue.leaseOpen.rawValue) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == owner,
              info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o777 == 0o600,
              info.st_nlink == 1, info.st_size <= 1024 else {
            close(fd)
            throw PowerLeaseError.message(PowerIssue.leasePermissions.rawValue)
        }
        descriptor = fd
    }
    deinit { close(descriptor) }
    public func heartbeat() { _ = futimes(descriptor, nil) }
    public func isFresh(now: TimeInterval = Date().timeIntervalSince1970, timeout: TimeInterval = 15) -> Bool {
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_nlink == 1 else { return false }
        let age = now - Double(info.st_mtimespec.tv_sec) - Double(info.st_mtimespec.tv_nsec) / 1e9
        return age >= -2 && age < timeout
    }
    public func writeStatus(_ status: String) {
        let data = Array((status + "\n").utf8.prefix(512))
        _ = data.withUnsafeBytes { pwrite(descriptor, $0.baseAddress, $0.count, 0) }
        _ = ftruncate(descriptor, off_t(data.count))
    }
    public func readStatus() -> String {
        var bytes = [UInt8](repeating: 0, count: 512)
        let count = pread(descriptor, &bytes, bytes.count, 0)
        guard count > 0 else { return "" }
        return String(decoding: bytes.prefix(Int(count)), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public protocol PowerSleepBackend {
    func sleepDisabled() throws -> Bool
    func setSleepDisabled(_ disabled: Bool) throws
}

/// Journal must be durable BEFORE changing the system setting. A restarted
/// helper restores first, never silently resumes an old user's session.
public struct PowerLeaseSession {
    public init() {}
    public func begin(backend: PowerSleepBackend, recordRecovery: () throws -> Void) throws {
        guard try !backend.sleepDisabled() else {
            throw PowerLeaseError.message(PowerIssue.alreadyDisabled.rawValue)
        }
        try recordRecovery()
        try backend.setSleepDisabled(true)
        guard try backend.sleepDisabled() else { throw PowerLeaseError.message(PowerIssue.rejected.rawValue) }
    }
    public func restore(backend: PowerSleepBackend, clearRecovery: () throws -> Void) throws {
        try backend.setSleepDisabled(false)
        guard try !backend.sleepDisabled() else { throw PowerLeaseError.message(PowerIssue.retry.rawValue) }
        try clearRecovery()
    }
    public static func parseSleepDisabled(_ output: String) throws -> Bool {
        for line in output.split(separator: "\n") {
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            if parts.first == "SleepDisabled", parts.count == 2 {
                if parts[1] == "0" { return false }
                if parts[1] == "1" { return true }
            }
        }
        throw PowerLeaseError.message(PowerIssue.read.rawValue)
    }
}
