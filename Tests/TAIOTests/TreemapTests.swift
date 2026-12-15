import Testing
import Foundation
@testable import TAIO

struct SystemMetricsTests {
    @Test func cpuBreakdownIncludesNiceAndSumsToOne() {
        let previous = CPUTicks(user: 100, system: 40, idle: 300, nice: 10)
        let current = CPUTicks(user: 130, system: 50, idle: 350, nice: 20)

        let usage = CPUTicks.usage(from: previous, to: current)

        #expect(abs(usage.user - 0.4) < 0.0001)
        #expect(abs(usage.system - 0.1) < 0.0001)
        #expect(abs(usage.idle - 0.5) < 0.0001)
        #expect(abs(usage.user + usage.system + usage.idle - 1) < 0.0001)
    }

    @Test func reclaimableInactiveMemoryIsNotReportedAsUsed() {
        let pageSize: UInt64 = 4_096
        let result = MemoryBreakdown.calculate(
            total: 100 * pageSize,
            pageSize: pageSize,
            counts: MemoryPageCounts(
                internalPages: 20,
                purgeablePages: 5,
                wiredPages: 10,
                compressedPages: 5,
                inactivePages: 50,
                freePages: 10,
                speculativePages: 5
            )
        )

        #expect(result.app == 15 * pageSize)
        #expect(result.wired == 10 * pageSize)
        #expect(result.compressed == 5 * pageSize)
        #expect(result.used == 30 * pageSize)
        #expect(result.available == 70 * pageSize)
        #expect(result.cached == 60 * pageSize)
    }
}

struct AppOffRuleTests {
    private let now = Date(timeIntervalSince1970: 10_000)

    @Test func disabledRuleNeverTriggers() {
        let app = application(windows: 0, memory: 2_000_000_000, backgroundSince: now.addingTimeInterval(-10_000))
        let rule = AppOffRule(isEnabled: false, closeWithoutWindows: true, backgroundMinutes: 5, memoryLimitMB: 100)
        #expect(rule.triggerReason(for: app, now: now) == nil)
    }

    @Test func enabledRuleUsesSafeDeterministicPriority() {
        let app = application(windows: 0, memory: 2_000_000_000, backgroundSince: now.addingTimeInterval(-10_000))
        let rule = AppOffRule(isEnabled: true, closeWithoutWindows: true, backgroundMinutes: 5, memoryLimitMB: 100)
        #expect(rule.triggerReason(for: app, now: now) == L10n.tr("no.visible.windows"))
    }

    private func application(windows: Int, memory: UInt64, backgroundSince: Date?) -> ManagedApplication {
        ManagedApplication(
            id: "com.example.app",
            processIdentifier: 42,
            name: "Example",
            bundleIdentifier: "com.example.app",
            bundleURL: nil,
            memoryBytes: memory,
            visibleWindowCount: windows,
            isActive: false,
            backgroundSince: backgroundSince
        )
    }
}

struct FinderToolsTests {
    @Test func hashesMatchKnownVector() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data("abc".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let values = Dictionary(uniqueKeysWithValues: try FinderToolsStore.hashes(for: file))
        #expect(values["MD5"] == "900150983cd24fb0d6963f7d28e17f72")
        #expect(values["SHA-1"] == "a9993e364706816aba3e25717850c26c9cd0d89d")
        #expect(values["SHA-256"] == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}

struct DiskNodeTests {
    @Test func usesAllocatedSizeWhenAvailable() {
        let node = DiskNode(
            url: URL(fileURLWithPath: "/tmp/example"),
            logicalSize: 10_000,
            allocatedSize: 4_096,
            modifiedAt: nil,
            isDirectory: false,
            children: []
        )
        #expect(node.size == 4_096)
    }

    @Test func fallsBackOnlyWhenAllocationIsUnknown() {
        let node = DiskNode(
            url: URL(fileURLWithPath: "/tmp/example"),
            logicalSize: 10_000,
            allocatedSize: nil,
            modifiedAt: nil,
            isDirectory: false,
            children: []
        )
        #expect(node.size == 10_000)
    }

    @Test func scansDirectoryHierarchy() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root.appending(path: "Nested"), withIntermediateDirectories: true)
        try Data(repeating: 7, count: 8_192).write(to: root.appending(path: "Nested/file.bin"))
        defer { try? FileManager.default.removeItem(at: root) }

        let (node, inaccessible) = try DiskScanner.scanSynchronously(root)
        #expect(inaccessible == 0)
        #expect(node.children.contains { $0.name == "Nested" })
        #expect(node.logicalSize >= 8_192)
    }
}

struct ApplicationAssociationTests {
    @Test func siblingApplicationsAndSharedContainersAreNeverHighConfidence() throws {
        for (candidate, shared) in [("com.example.Editor.Pro", false), ("com.example.Editor.helper.plist", false),
                                    ("com.example.Editor", true), ("com.example.Editor.plist", true),
                                    ("com.example. Editor", false)] {
            let score = try #require(ApplicationsStore.associationConfidence(
                candidate: candidate, bundleIdentifier: "com.example.Editor", normalizedAppName: "editor",
                sharedContainer: shared
            ))
            #expect(score < 90)
        }
        #expect(ApplicationsStore.associationConfidence(candidate: "com.example.Editor.savedState",
                bundleIdentifier: "com.example.Editor", normalizedAppName: "editor") == 100)
    }

    @Test func exactBundleIdentifierIsHighConfidence() {
        let confidence = ApplicationsStore.associationConfidence(
            candidate: "com.example.Editor.plist",
            bundleIdentifier: "com.example.Editor",
            normalizedAppName: "editor"
        )
        #expect(confidence == 100)
    }

    @Test func unrelatedUserDataIsNeverSelected() {
        let confidence = ApplicationsStore.associationConfidence(
            candidate: "ImportantProject",
            bundleIdentifier: "com.example.Editor",
            normalizedAppName: "editor"
        )
        #expect(confidence == nil)
    }
}

struct ArchiveIntegrationTests {
    @Test @MainActor func zipRoundTrip() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let source = root.appending(path: "Input", directoryHint: .isDirectory)
        let archive = root.appending(path: "Input.zip")
        let output = root.appending(path: "Output", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try Data("TAIO archive test".utf8).write(to: source.appending(path: "sample.txt"))
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ArchiveStore()
        store.compress(source: source, destination: archive, format: .zip)
        try await waitForJobs(in: store)
        #expect(FileManager.default.fileExists(atPath: archive.path))

        store.extract(source: archive, destination: output)
        try await waitForJobs(in: store)
        let restored = output.appending(path: "Input/sample.txt")
        #expect((try? Data(contentsOf: restored)) == Data("TAIO archive test".utf8))
    }

    @Test @MainActor func zipWithoutParentExtractsContentsAtRoot() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let source = root.appending(path: "Input", directoryHint: .isDirectory)
        let archive = root.appending(path: "Flat.zip")
        let output = root.appending(path: "Output", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try Data("flat archive".utf8).write(to: source.appending(path: "sample.txt"))
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ArchiveStore()
        store.compress(source: source, destination: archive, format: .zip, keepParentFolder: false)
        try await waitForJobs(in: store)
        store.extract(source: archive, destination: output)
        try await waitForJobs(in: store)

        #expect((try? Data(contentsOf: output.appending(path: "sample.txt"))) == Data("flat archive".utf8))
        #expect(!FileManager.default.fileExists(atPath: output.appending(path: "Input/sample.txt").path))
    }

    @MainActor private func waitForJobs(in store: ArchiveStore) async throws {
        for _ in 0..<100 {
            if store.jobs.allSatisfy({ $0.state != .running }) {
                if case let .failed(message) = store.jobs.first?.state { throw TestFailure(message) }
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw TestFailure("archive operation timed out")
    }
}

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
