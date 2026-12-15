import Foundation
import Testing
@testable import TAIO

struct WorkerTests {
    @Test func detachedIndexKeepsTheOriginalIdentities() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "test.log")
        try Data(repeating: 41, count: 8192).write(to: url)
        let request = JunkScanRequest(locations: JunkLocations(), folder: directory,
                                      cutoff: .distantFuture, minimum: 0, kinds: [.log])
        let index = try await FileWorkers.junk(request) { _ in }
        #expect(index.report.matches == 1)
        let group = try #require(index.report.groups.keys.first)
        let page = try index.page(.init(group: group, query: "test.log"))
        let item = try #require(page.items.first)
        #expect(item.isCurrent())
        try Data(repeating: 42, count: 8192).write(to: url, options: .atomic)
        #expect(!item.isCurrent())
    }

    @Test func diskSnapshotPreservesTreeAndRejectsTruncation() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let folder = root.appending(path: "目录")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = folder.appending(path: "A\nB")
        try Data(repeating: 52, count: 16384).write(to: file)
        let (tree, count) = try await FileWorkers.disk(root, bookmarks: [])
        #expect(count == 0 && tree.complete && tree.logicalSize == 16384)
        let leaf = try #require(tree.children.first?.children.first)
        #expect(leaf.name == "A\nB")
        try leaf.trashIfUnchanged { _ in }
        try Data([0]).write(to: file, options: .atomic)
        #expect(throws: Error.self) { try tree.trashIfUnchanged { _ in Issue.record("Changed file") } }
        #expect(throws: Error.self) { try DiskSnapshot.read(from: file) }
    }

    @Test func workerPackagingCoversEveryRole() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let script = try String(contentsOf: root.appending(path: "Scripts/package-workers.sh"), encoding: .utf8)
        let names = try #require(script.components(separatedBy: "for role in ").last?.components(separatedBy: ";").first)
        #expect(Set(names.split(separator: " ").map(String.init)) == Set(WorkerRole.allCases.map(\.rawValue)))
        #expect(!WorkerRole.allCases.contains { $0.owns(getpid()) })
    }
}
