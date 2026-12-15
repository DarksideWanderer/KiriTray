import Foundation
import AppKit
import Testing
@testable import TAIO

struct FinderContextTests {
    @Test func volumeRootsTrackMountRenameAndEjectWithoutExpandingGrants() {
        let shared = URL(fileURLWithPath: "/Volumes/共享 盘", isDirectory: true)
        let renamed = URL(fileURLWithPath: "/Volumes/改名后", isDirectory: true)
        let granted = URL(fileURLWithPath: "/Volumes/其他/已授权", isDirectory: true)
        var config = FinderMenuConfiguration(token: "fixture", roots: [granted.path], directories: [])
        let unwanted = ["/", "/System/Volumes/Data", "/Volumes/.hidden", "/Volumes/普通/子目录"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        #expect(config.watchedDirectories(mounts: [shared]) == [granted])
        config.roots.append("/Volumes")
        let base: Set<URL> = [granted, URL(fileURLWithPath: "/Volumes", isDirectory: true)]
        #expect(config.watchedDirectories(mounts: unwanted + [shared, shared]) == base.union([shared]))
        #expect(config.watchedDirectories(mounts: [renamed]) == base.union([renamed]))
        #expect(config.watchedDirectories(mounts: []) == base)
        config.roots.removeAll()
        #expect(config.watchedDirectories(mounts: [shared]).isEmpty)
    }

    @Test func finderErrorsDistinguishAutomationTimeoutAndNonFileLocations() {
        for code: Int32 in [-1743, -1744, -1712, -1700, -1728, -600, -999] {
            do {
                _ = try FinderContextReader.parse(Data("!\(code)\n".utf8))
                Issue.record("Expected a Finder error")
            } catch {
                #expect((error as NSError).code == Int(code))
            }
        }
        #expect(FinderContextReader.failure(-1743).localizedDescription == L10n.tr("finder.automation.denied"))
        #expect(FinderContextReader.failure(-1712).localizedDescription == L10n.tr("finder.timeout"))
        #expect(FinderContextReader.failure(-1700).localizedDescription == L10n.tr("finder.invalid.location"))
    }

    // These are path fixtures. Only a Finder host can confirm menu delivery.
    @Test @MainActor func mountedAndCloudPathsSurviveBothMenuRoutes() throws {
        let target = NSObject()
        let config = FinderMenuConfiguration(token: "fixture", roots: ["/Users/example", "/Volumes"], directories: [])
        for folder in ["/Users/example/Documents/样例",
                       "/Users/example/Library/Mobile Documents/com~apple~CloudDocs/样例",
                       "/Volumes/共享盘 WebDAV/样例", "/Volumes/移动 SSD/样例"] {
            for selection in [[], [folder + "/中文 demo.txt"], [folder + "/a b", folder + "/另一个 & 路径"]] {
                let data = Data((([folder] + selection).joined(separator: "\0") + "\n").utf8)
                let parsed = try FinderContextReader.parse(data)
                let context = FinderMenuRequest(token: config.token, action: "settings",
                                                directory: parsed.directory, selected: parsed.selected)
                for registry in [FinderMenuActionRegistry(), nil] {
                    let menu = FinderContextMenu.make(context: context, configuration: config, target: target,
                                                      selector: NSSelectorFromString("performAction:"), registry: registry)
                    #expect(menu.item(withTitle: L10n.tr("taio.screenshot")) != nil)
                    let hiddenItems = menu.items.filter { $0.title == L10n.tr("toggle.hidden.files") }
                    #expect(hiddenItems.count == 1)
                    let toggle = try #require(hiddenItems.first)
                    let toggleRequest = try #require(registry?.request(for: toggle.tag) ?? (toggle.representedObject as? FinderMenuRequest))
                    let toggleURL = try #require(toggleRequest.callbackURL)
                    #expect(try FinderMenuRequest.decode(toggleURL, token: config.token).action == "toggleHidden")
                    #expect((menu.item(withTitle: L10n.tr("taio.compress")) != nil) == !selection.isEmpty)
                    let item = try #require(menu.item(withTitle: L10n.tr("copy.path")))
                    let request = try #require(registry?.request(for: item.tag) ?? (item.representedObject as? FinderMenuRequest))
                    let url = try #require(request.callbackURL)
                    let decoded = try FinderMenuRequest.decode(url, token: config.token)
                    #expect(decoded.action == "copyPath")
                    #expect(decoded.directory == folder)
                    #expect(decoded.selected == selection)
                }
            }
        }
    }

    @Test func unmountedServerAddressesAreNotFileSystemPaths() {
        for address in ["smb://example.invalid/share", "https://example.invalid/volume", "network://"] {
            #expect(throws: Error.self) { try FinderContextReader.parse(Data(address.utf8)) }
        }
    }

    @Test @MainActor func copiedFinderMenuRetainsActionWithoutRepresentedObject() throws {
        let registry = FinderMenuActionRegistry()
        let target = NSObject()
        let request = FinderMenuRequest(token: "session", action: "settings", directory: "/tmp/测试", selected: ["/tmp/测试/a.txt"])
        let config = FinderMenuConfiguration(token: "session", roots: ["/tmp"], directories: [])
        let menu = FinderContextMenu.make(context: request, configuration: config, target: target, selector: NSSelectorFromString("performAction:"), registry: registry)
        let original = try #require(menu.items.first(where: { $0.title == L10n.tr("copy.path") }))
        #expect(original.representedObject == nil)
        let copied = NSMenuItem(title: original.title, action: original.action, keyEquivalent: "")
        copied.tag = original.tag
        #expect(copied.representedObject == nil)
        let action = try #require(registry.request(for: copied.tag))
        #expect(action.action == "copyPath")
        #expect(action.selected == request.selected)
        #expect(try FinderMenuRequest.decode(#require(action.callbackURL), token: "session").directory == request.directory)
        let template = try #require(menu.items.first?.submenu?.items.first)
        #expect(template.representedObject == nil)
        #expect(registry.request(for: template.tag)?.action == "newFile")
        #expect(registry.request(for: template.tag)?.parameter == "txt")
    }

    @Test @MainActor func localMenuPassesTypedSelectionWithoutRegistry() throws {
        let request = FinderMenuRequest(token: "x", action: "settings", directory: "/tmp",
                                        selected: (0..<128).map { "/tmp/文件 \($0)" })
        let config = FinderMenuConfiguration(token: "x", roots: ["/tmp"], directories: [])
        let menu = FinderContextMenu.make(context: request, configuration: config,
                                          target: NSObject(), selector: NSSelectorFromString("menuAction:"))
        let item = try #require(menu.items.first { $0.title == L10n.tr("copy.path") })
        let payload = try #require(item.representedObject as? FinderMenuRequest)
        #expect(payload.action == "copyPath")
        #expect(try payload.validated(token: "x").selected == request.selected)
    }

    @Test @MainActor func oversizedMenuNeverOperatesOnAPartialSelection() throws {
        let registry = FinderMenuActionRegistry()
        let request = FinderMenuRequest(token: "x", action: "settings", directory: "/tmp",
                                        selected: (0..<129).map { "/tmp/\($0)" })
        let config = FinderMenuConfiguration(token: "x", roots: ["/tmp"], directories: [])
        let menu = FinderContextMenu.make(context: request, configuration: config,
                                          target: NSObject(), selector: NSSelectorFromString("performAction:"), registry: registry)
        #expect(menu.items.count == 1)
        let warning = try #require(menu.items.first)
        #expect(warning.action == nil)
        #expect(!warning.isEnabled)
        #expect(registry.request(for: warning.tag) == nil)
    }

    @Test func overlappingFinderMenusKeepDistinctActionsAndExpireSafely() throws {
        let registry = FinderMenuActionRegistry(retainedMenuCount: 2)
        let first = FinderMenuRequest(token: "x", action: "copyPath", directory: "/tmp/first", selected: [])
        var second = first; second.directory = "/tmp/second"
        let firstTag = try #require(registry.register([first]).first)
        let secondTag = try #require(registry.register([second]).first)
        #expect(firstTag != secondTag)
        #expect(registry.request(for: firstTag)?.directory == first.directory)
        #expect(registry.request(for: secondTag)?.directory == second.directory)
        _ = registry.register([second])
        #expect(registry.request(for: firstTag) == nil)
        #expect(registry.request(for: secondTag)?.directory == second.directory)
        #expect(registry.request(for: 0) == nil)
    }

    @Test func requestRoundTripsUnicodeAndRejectsForgedToken() throws {
        let request = FinderMenuRequest(token: "session", action: "copyPath", directory: "/tmp/测试 & 文件", selected: ["/tmp/测试 & 文件/a.txt"])
        let url = try #require(request.callbackURL)
        #expect(try FinderMenuRequest.decode(url, token: "session").selected == request.selected)
        #expect(throws: Error.self) { try FinderMenuRequest.decode(url, token: "other") }
    }
    @Test func requestsRejectUnknownActionsAndNonFilePaths() throws {
        #expect(throws: Error.self) { try FinderMenuRequest(token: "x", action: "execute", directory: "/tmp", selected: []).validated(token: "x") }
        #expect(throws: Error.self) { try FinderMenuRequest(token: "x", action: "newFile", directory: "https://example.com", selected: []).validated(token: "x") }
    }
    @Test func directoryContainmentDoesNotAcceptSiblingPrefixes() {
        let root = URL(fileURLWithPath: "/tmp/allowed")
        #expect(FinderFileOperations.isInside(root.appending(path: "sub/file"), directory: root))
        #expect(!FinderFileOperations.isInside(URL(fileURLWithPath: "/tmp/allowed-other/file"), directory: root))
        #expect(!FinderFileOperations.isInside(root.appending(path: "../outside"), directory: root))
    }
    @Test func createNeverOverwritesExistingData() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "原文件.txt")
        try FinderFileOperations.create(at: file, contents: Data("original".utf8))
        #expect(throws: Error.self) { try FinderFileOperations.create(at: file, contents: Data("replacement".utf8)) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "original")
    }
    @Test func directNewFileNumbersConflictsAndPreservesOriginals() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appendingPathComponent("未命名.txt")
        try Data("original".utf8).write(to: original)
        let second = try FinderFileOperations.createInDirectory(folder, fileName: "未命名.txt", contents: Data("second".utf8))
        let third = try FinderFileOperations.createInDirectory(folder, fileName: "未命名.txt", contents: Data())
        #expect(second.lastPathComponent == "未命名 2.txt")
        #expect(third.lastPathComponent == "未命名 3.txt")
        #expect(try String(contentsOf: original, encoding: .utf8) == "original")
        #expect(try String(contentsOf: second, encoding: .utf8) == "second")
        #expect(throws: Error.self) { try FinderFileOperations.createInDirectory(folder, fileName: "../escape", contents: Data()) }
    }

    @Test func directNewFileCopiesTemplateAndPropagatesDirectoryFailure() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let template = folder.appendingPathComponent("template.md")
        try Data("# template\n".utf8).write(to: template)
        let created = try FinderFileOperations.createInDirectory(folder, fileName: "未命名.md", contents: Data(), template: template)
        #expect(try Data(contentsOf: created) == Data(contentsOf: template))
        #expect(throws: Error.self) { try FinderFileOperations.createInDirectory(folder.appendingPathComponent("missing"), fileName: "new.txt", contents: Data()) }
    }
    @Test func coordinatedCopyAndMoveRespectConflicts() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let to = base.appending(path: "to")
        try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let source = base.appending(path: "a.txt")
        try Data("data".utf8).write(to: source)
        let copied = try FinderFileOperations.transfer(source: source, to: to, move: false)
        #expect(FileManager.default.fileExists(atPath: source.path))
        #expect(try Data(contentsOf: copied) == Data("data".utf8))
        #expect(throws: Error.self) { try FinderFileOperations.transfer(source: source, to: to, move: true) }
        #expect(FileManager.default.fileExists(atPath: source.path))
        try FileManager.default.removeItem(at: copied)
        _ = try FinderFileOperations.transfer(source: source, to: to, move: true)
        #expect(!FileManager.default.fileExists(atPath: source.path))
    }
    @Test func cannotMoveDirectoryIntoItsDescendant() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let child = base.appending(path: "child")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        #expect(throws: Error.self) { try FinderFileOperations.transfer(source: base, to: child, move: true) }
        #expect(FileManager.default.fileExists(atPath: base.path))
    }
}
