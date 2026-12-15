import Foundation
import Testing
@testable import TAIO

struct FinderArchiveTests {
    @Test(arguments: [false, true]) func multipleFilesRoundTrip(tar: Bool) async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let a = root.appendingPathComponent("中文 & $(test).txt")
        let folder = root.appendingPathComponent("文件夹")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("first".utf8).write(to: a)
        try Data("nested".utf8).write(to: folder.appendingPathComponent("内容.txt"))
        let archive = root.appendingPathComponent(tar ? "result.tar.gz" : "result.zip")
        _ = try await FinderArchive.create(items: [a, folder], destination: archive, tarGzip: tar)
        let output = root.appendingPathComponent("output")
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        let process = Process(); process.executableURL = URL(fileURLWithPath: tar ? "/usr/bin/tar" : "/usr/bin/ditto")
        process.arguments = tar ? ["-xf", archive.path, "-C", output.path] : ["-x", "-k", archive.path, output.path]
        try process.run(); process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(try String(contentsOf: output.appendingPathComponent(a.lastPathComponent), encoding: .utf8) == "first")
        #expect(try String(contentsOf: output.appendingPathComponent("文件夹/内容.txt"), encoding: .utf8) == "nested")
        let staged = root.appending(path: "TAIO 解压")
        try await ArchiveEngine.extract(archive, to: staged)
        #expect(try Data(contentsOf: staged.appending(path: a.lastPathComponent)) == Data("first".utf8))
        #expect(try Data(contentsOf: staged.appending(path: "文件夹/内容.txt")) == Data("nested".utf8))
        #expect(ArchiveEngine.destination(for: archive, in: root).lastPathComponent == "result")
        await #expect(throws: (any Error).self) { try await ArchiveEngine.extract(archive, to: staged) }
        let before = try Data(contentsOf: archive)
        do {
            _ = try await FinderArchive.create(items: [a], destination: archive, tarGzip: tar)
            Issue.record("Existing archive was overwritten")
        } catch { #expect((error as NSError).code == NSFileWriteFileExistsError) }
        #expect(try Data(contentsOf: archive) == before)
    }
    @Test func compressionRequestsRequireSelectionAndKnownFormat() throws {
        #expect(throws: Error.self) { try FinderMenuRequest(token: "x", action: "compress", parameter: "zip", directory: "/tmp", selected: []).validated(token: "x") }
        #expect(throws: Error.self) { try FinderMenuRequest(token: "x", action: "compress", parameter: "shell", directory: "/tmp", selected: ["/tmp/a"]).validated(token: "x") }
        let request = FinderMenuRequest(token: "x", action: "compress", parameter: "zip", directory: "/tmp", selected: ["/tmp/a"])
        #expect(try FinderMenuRequest.decode(#require(request.callbackURL), token: "x").parameter == "zip")
    }

    @Test func archiveEntryBoundariesAndCorruptOutput() async throws {
        #expect(ArchiveEngine.validEntry("目录/文件.txt"))
        #expect(!ArchiveEngine.validEntry("/absolute"))
        #expect(!ArchiveEngine.validEntry("directory/../other.txt"))
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let archive = root.appending(path: "测试.zip")
        let target = root.appending(path: "output")
        try Data("not an archive".utf8).write(to: archive)
        try fm.createDirectory(at: root.appending(path: "测试"), withIntermediateDirectories: true)
        #expect(ArchiveEngine.destination(for: archive, in: root).lastPathComponent == "测试 2")
        await #expect(throws: (any Error).self) { try await ArchiveEngine.extract(archive, to: target) }
        #expect(!fm.fileExists(atPath: target.path))
        #expect(try fm.contentsOfDirectory(atPath: root.path).count == 2)
    }

    @Test func singleFileStreamsRoundTrip() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let data = Data("一二三\n".utf8)
        let input = root.appending(path: "测试")
        try data.write(to: input)
        for ext in ["xz", "zstd", "gz"] {
            guard let tool = ArchiveEngine.executable([ext == "gz" ? "gzip" : ext]) else { continue }
            let compressed = input.appendingPathExtension(ext)
            try await ArchiveEngine.run(tool, arguments: ["-c", "--", input.path], output: compressed)
            let target = ArchiveEngine.destination(for: compressed, in: root)
            try await ArchiveEngine.extract(compressed, to: target)
            #expect(try Data(contentsOf: target) == data)
        }
    }
}
