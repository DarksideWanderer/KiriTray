import Foundation
import Darwin
import Testing
import TAIOPowerSupport
@testable import TAIO

private final class FakeSleepBackend: PowerSleepBackend {
    var disabled = false
    var events: [String] = []
    var ignoreSet = false
    var failSet = false
    func sleepDisabled() throws -> Bool { events.append("read"); return disabled }
    func setSleepDisabled(_ value: Bool) throws {
        events.append(value ? "on" : "off")
        if failSet { throw PowerLeaseError.message("failure") }
        if !ignoreSet { disabled = value }
    }
}

struct PowerLeaseTests {
    @Test func systemStateParsingFailsClosed() throws {
        #expect(try PowerLeaseSession.parseSleepDisabled("System-wide power settings:\n SleepDisabled\t0\n") == false)
        #expect(try PowerLeaseSession.parseSleepDisabled(" SleepDisabled 1") == true)
        #expect(throws: (any Error).self) { try PowerLeaseSession.parseSleepDisabled("sleep 1") }
        #expect(throws: (any Error).self) { try PowerLeaseSession.parseSleepDisabled("SleepDisabled 2") }
    }
    @Test func journalIsDurableBeforeEnable() throws {
        let backend = FakeSleepBackend()
        try PowerLeaseSession().begin(backend: backend) { backend.events.append("journal") }
        #expect(backend.events == ["read", "journal", "on", "read"])
        #expect(backend.disabled)
    }
    @Test func existingExternalSettingIsNeverTakenOver() {
        let backend = FakeSleepBackend(); backend.disabled = true
        #expect(throws: (any Error).self) {
            try PowerLeaseSession().begin(backend: backend) { backend.events.append("journal") }
        }
        #expect(backend.events == ["read"])
        #expect(backend.disabled)
    }
    @Test func journalFailureCannotEnable() {
        let backend = FakeSleepBackend()
        #expect(throws: (any Error).self) {
            try PowerLeaseSession().begin(backend: backend) { throw PowerLeaseError.message("disk full") }
        }
        #expect(backend.events == ["read"])
        #expect(!backend.disabled)
    }
    @Test func refusedSystemChangeIsNotReportedAsEnabled() {
        let backend = FakeSleepBackend(); backend.ignoreSet = true
        #expect(throws: (any Error).self) { try PowerLeaseSession().begin(backend: backend, recordRecovery: {}) }
    }
    @Test func recoveryClearsOnlyAfterVerifiedRestore() throws {
        let backend = FakeSleepBackend(); backend.disabled = true
        try PowerLeaseSession().restore(backend: backend) { backend.events.append("clear") }
        #expect(backend.events == ["off", "read", "clear"])
    }
    @Test func failedRecoveryRetainsJournalForLaunchdRetry() {
        let backend = FakeSleepBackend(); backend.disabled = true; backend.ignoreSet = true
        #expect(throws: (any Error).self) {
            try PowerLeaseSession().restore(backend: backend) { backend.events.append("clear") }
        }
        #expect(!backend.events.contains("clear"))
    }
    @Test func commandFailureRetainsJournal() {
        let backend = FakeSleepBackend(); backend.failSet = true
        #expect(throws: (any Error).self) {
            try PowerLeaseSession().restore(backend: backend) { backend.events.append("clear") }
        }
        #expect(backend.events == ["off"])
    }
    @Test func leaseExpiresAndUnlinkEndsSession() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try PowerLeaseFile(path: url.path, owner: getuid(), create: true)
        file.writeStatus("pending"); file.heartbeat()
        #expect(file.readStatus() == "pending")
        #expect(file.isFresh())
        #expect(!file.isFresh(now: Date().timeIntervalSince1970 + 16))
        try FileManager.default.removeItem(at: url)
        #expect(!file.isFresh())
        file.writeStatus("stopped")
        #expect(file.readStatus() == "stopped")
    }
    @Test func symlinkAndHardlinkAreRejected() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let original = dir.appendingPathComponent("original").path
        let file = try PowerLeaseFile(path: original, owner: getuid(), create: true)
        file.writeStatus("unchanged")
        let symbolic = dir.appendingPathComponent("symlink").path
        try FileManager.default.createSymbolicLink(atPath: symbolic, withDestinationPath: original)
        #expect(throws: (any Error).self) { try PowerLeaseFile(path: symbolic, owner: getuid()) }
        let hard = dir.appendingPathComponent("hardlink").path
        try FileManager.default.linkItem(atPath: original, toPath: hard)
        #expect(throws: (any Error).self) { try PowerLeaseFile(path: hard, owner: getuid()) }
        #expect(file.readStatus() == "unchanged")
    }
    @Test func insecurePermissionsAreRejected() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try PowerLeaseFile(path: url.path, owner: getuid(), create: true)
        #expect(fchmod(file.descriptor, 0o644) == 0)
        #expect(throws: (any Error).self) { try PowerLeaseFile(path: url.path, owner: getuid()) }
    }
    @Test @MainActor func shellAndAppleScriptQuotingPreserveLiteralInput() {
        #expect(ClamshellSleepController.shellQuote("a'$(whoami)`b") == "'a'\\''$(whoami)`b'")
        #expect(ClamshellSleepController.appleScriptString("a\\\"b") == "\"a\\\\\\\"b\"")
    }
}
