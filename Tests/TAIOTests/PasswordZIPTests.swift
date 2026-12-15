import Foundation
import Testing
@testable import TAIO

struct PasswordZIPTests {
    private func sample() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func protectedMultiSelectionNeedsCorrectPasswordAndLeavesNoPartialFiles() async throws {
        let fm = FileManager.default, root = try sample()
        defer { try? fm.removeItem(at: root) }
        let folder = root.appending(path: "中文 目录"), file = root.appending(path: "-item.txt")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let payload = Data((0..<350_000).map { UInt8(truncatingIfNeeded: $0) })
        try payload.write(to: folder.appending(path: "数据.bin"))
        try Data("protected text".utf8).write(to: file)
        let out = root.appending(path: "result.zip"), password = "测 试-$:✓"
        _ = try await PasswordZIP.create(items: [folder, file], to: out, password: password, level: 6, keepParent: true)
        #expect(try PasswordZIP.encrypted(out))
        let zip = try Data(contentsOf: out)
        #expect(zip.range(of: Data(password.utf8)) == nil)
        // AES extra field, vendor AE, strength 3 (256-bit), Deflate.
        #expect(zip.range(of: Data([0x41, 0x45, 3, 8, 0])) != nil)
        let dest = root.appending(path: "out")
        for value in ["", "wrong"] {
            await #expect(throws: ArchiveEngine.Failure.self) {
                try await ArchiveEngine.extract(out, to: dest, password: value)
            }
            #expect(!fm.fileExists(atPath: dest.path))
            #expect(try !fm.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".TAIO-Archive-") })
        }
        try await ArchiveEngine.extract(out, to: dest, password: password)
        #expect(try Data(contentsOf: dest.appending(path: "中文 目录/数据.bin")) == payload)
        #expect(try Data(contentsOf: dest.appending(path: "-item.txt")) == Data("protected text".utf8))
    }

    @Test @MainActor func storeUsesPasswordAndNeverSilentlyWritesPlaintext() async throws {
        let fm = FileManager.default, root = try sample()
        defer { try? fm.removeItem(at: root) }
        let store = ArchiveStore(), item = root.appending(path: "one.txt"), out = root.appending(path: "one.zip")
        try Data("example".utf8).write(to: item)
        store.password = "example-secret"
        store.compress(source: item, destination: out, format: .zip)
        #expect(store.password.isEmpty)
        for _ in 0..<200 where store.jobs.first?.state == .running { try await Task.sleep(for: .milliseconds(25)) }
        #expect(store.jobs.first?.state == .succeeded)
        #expect(try PasswordZIP.encrypted(out))
        let other = root.appending(path: "two.tar.gz")
        store.password = "example-secret"
        store.compress(source: item, destination: other, format: .tarGzip)
        guard case .failed = store.jobs.first?.state else { Issue.record("Unsupported password was ignored"); return }
        #expect(!fm.fileExists(atPath: other.path))
    }

    @Test func cancellationBeforePublishAndLinkRejection() async throws {
        let fm = FileManager.default, root = try sample()
        defer { try? fm.removeItem(at: root) }
        let source = root.appending(path: "a.txt"), link = root.appending(path: "alias"), out = root.appending(path: "result.zip")
        try Data("ok".utf8).write(to: source)
        try fm.createSymbolicLink(at: link, withDestinationURL: source)
        await #expect(throws: ArchiveEngine.Failure.self) {
            try await PasswordZIP.create(items: [source, link], to: out, password: "pass", level: 6, keepParent: true)
        }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await PasswordZIP.create(items: [source], to: out, password: "pass", level: 6, keepParent: true)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!fm.fileExists(atPath: out.path))
        #expect(try !fm.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".TAIO-Archive-") })
    }

    @Test func interoperatesWithLegacyZipAndRejectsCorruptContent() async throws {
        let fm = FileManager.default, root = try sample()
        defer { try? fm.removeItem(at: root) }
        let file = root.appending(path: "item.txt"), original = Data("archive test".utf8)
        try original.write(to: file)
        let external = root.appending(path: "legacy.zip")
        // Public fixture string only. The production ZIP implementation uses no subprocess.
        try await ArchiveEngine.run("/usr/bin/zip", arguments: ["-P", "fixture", external.path, "item.txt"], directory: root)
        let dest = root.appending(path: "legacy-out")
        try await ArchiveEngine.extract(external, to: dest, password: "fixture")
        #expect(try Data(contentsOf: dest.appending(path: "item.txt")) == original)
        let out = root.appending(path: "aes.zip")
        _ = try await PasswordZIP.create(items: [file], to: out, password: "fixture", level: 6, keepParent: true)
        let copy = root.appending(path: "external-out")
        try await ArchiveEngine.run("/usr/bin/bsdtar", arguments: ["-xOf", out.path, "--passphrase", "fixture"], output: copy)
        #expect(try Data(contentsOf: copy) == original)
        var data = try Data(contentsOf: out)
        let headerSize = 30 + Int(data[26]) + Int(data[27]) * 256 + Int(data[28]) + Int(data[29]) * 256
        data[headerSize + 18] ^= 0x20
        try data.write(to: out)
        let bad = root.appending(path: "bad")
        await #expect(throws: ArchiveEngine.Failure.self) {
            try await ArchiveEngine.extract(out, to: bad, password: "fixture")
        }
        #expect(!fm.fileExists(atPath: bad.path))
    }
}
