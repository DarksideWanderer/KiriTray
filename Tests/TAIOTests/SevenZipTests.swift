import Foundation
import Testing
@testable import TAIO

@Suite(.enabled(if: SevenZip.tool != nil), .serialized)
@MainActor
struct SevenZipTests {
    private func root() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath()
    }

    private func finish(_ store: ArchiveStore) async throws -> URL {
        for _ in 0..<400 where store.jobs.first?.state == .running {
            try await Task.sleep(for: .milliseconds(50))
        }
        let job = try #require(store.jobs.first)
        try #require(job.state == .succeeded)
        return job.destination
    }

    @Test func passwordProtectsNamesAndRestoresMultiSelectionAcrossFolders() async throws {
        let fm = FileManager.default, dir = try root()
        defer { try? fm.removeItem(at: dir) }
        let first = dir.appending(path: "保密样本.txt"), second = dir.appending(path: "nested/-two.txt")
        try fm.createDirectory(at: second.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("one".utf8).write(to: first)
        try Data("two".utf8).write(to: second)
        let store = ArchiveStore(), archive = dir.appending(path: "result.7z")
        let password = "7测试 密码✓"
        store.password = password
        store.compress(items: [first, second], destination: archive, format: .sevenZip)
        #expect(store.password.isEmpty)
        _ = try await finish(store)
        let tool = try #require(SevenZip.tool)
        let listing = dir.appending(path: "listing")
        let (status, _) = try await ProcessOutputDrain.run(tool, arguments: ["l", "-ba", "--", archive.path], output: listing)
        #expect(status != 0)
        #expect(try !String(contentsOf: listing, encoding: .utf8).contains("保密样本"))
        let decoded = dir.appending(path: "decoded")
        for value in ["", "wrong"] {
            await #expect(throws: ArchiveEngine.Failure.self) {
                try await ArchiveEngine.extract(archive, to: decoded, password: value)
            }
            #expect(!fm.fileExists(atPath: decoded.path))
        }
        try await ArchiveEngine.extract(archive, to: decoded, password: password)
        #expect(try Data(contentsOf: decoded.appending(path: first.lastPathComponent)) == Data("one".utf8))
        #expect(try Data(contentsOf: decoded.appending(path: "-two.txt")) == Data("two".utf8))
    }

    @Test(arguments: [false, true])
    func splitRoundTripMissingVolumeAndCollision(encrypted: Bool) async throws {
        let fm = FileManager.default, dir = try root()
        defer { try? fm.removeItem(at: dir) }
        let input = dir.appending(path: "sample.bin"), target = dir.appending(path: "result.7z")
        var data = Data(count: 2_200_000)
        data.withUnsafeMutableBytes { raw in
            let words = raw.bindMemory(to: UInt64.self)
            var state: UInt64 = 23481
            for i in words.indices {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                words[i] = state
            }
        }
        try data.write(to: input)
        let store = ArchiveStore(), password = encrypted ? "示例 pass" : ""
        store.password = password
        store.splitVolumeMB = 1
        store.compressionLevel = 0
        store.compress(source: input, destination: target, format: .sevenZip)
        let first = try await finish(store)
        #expect(first.lastPathComponent == "result.7z.001")
        let part = first.deletingLastPathComponent().appending(path: "result.7z.002")
        #expect(try fm.contentsOfDirectory(atPath: first.deletingLastPathComponent().path).count == 3)
        let decoded = dir.appending(path: "decoded")
        try await ArchiveEngine.extract(first, to: decoded, password: password)
        #expect(try Data(contentsOf: decoded.appending(path: "sample.bin")) == data)
        let bad = dir.appending(path: "bad")
        await #expect(throws: ArchiveEngine.Failure.self) {
            try await ArchiveEngine.extract(part, to: bad, password: password)
        }
        await #expect(throws: (any Error).self) {
            try await SevenZip.create(items: [input], to: target, keepParent: true, password: password,
                                      volumeMB: 1, level: 1, solid: true)
        }
        try fm.moveItem(at: part, to: dir.appending(path: "held"))
        await #expect(throws: ArchiveEngine.Failure.self) {
            try await ArchiveEngine.extract(first, to: bad, password: password)
        }
        #expect(!fm.fileExists(atPath: bad.path))
        #expect(try !fm.contentsOfDirectory(atPath: dir.path).contains { $0.hasPrefix(".TAIO-Archive-") })
    }

    @Test func cancelledOperationCleansStagedVolumes() async throws {
        let fm = FileManager.default, dir = try root()
        defer { try? fm.removeItem(at: dir) }
        let source = dir.appending(path: "input.bin"), target = dir.appending(path: "cancel.7z")
        try Data(repeating: 0x61, count: 16 * 1024 * 1024).write(to: source)
        let operation = Task {
            try await SevenZip.create(items: [source], to: target, keepParent: true,
                                      password: "fixture", volumeMB: 1, level: 5, solid: true)
        }
        var didStage = false
        for _ in 0..<1000 {
            if try fm.contentsOfDirectory(atPath: dir.path).contains(where: { $0.hasPrefix(".TAIO-Archive-") }) {
                didStage = true
                break
            }
            try await Task.sleep(for: .milliseconds(3))
        }
        operation.cancel()
        #expect(didStage)
        await #expect(throws: CancellationError.self) { try await operation.value }
        #expect(try fm.contentsOfDirectory(atPath: dir.path) == ["input.bin"])
    }
}
