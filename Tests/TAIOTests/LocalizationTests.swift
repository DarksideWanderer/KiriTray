import AppKit
import TAIOPowerSupport
import Foundation
import Testing
@testable import TAIO

struct LocalizationTests {
    private let project = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func table(_ directory: String, _ language: String, _ name: String = "Localizable") throws -> [String: String] {
        let url = project.appending(path: "\(directory)/\(language).lproj/\(name).strings")
        let data = try Data(contentsOf: url)
        let values = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").filter { $0.hasPrefix("\"") }
        #expect(values.count == lines.count, "Duplicate or malformed keys in \(url.path)")
        return values
    }

    @Test func publicNameMatchesBundledExecutableAndFinderHandoff() throws {
        let plist = try Data(contentsOf: project.appending(path: "Resources/Info.plist"))
        let info = try #require(PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any])
        for key in ["CFBundleExecutable", "CFBundleName", "CFBundleDisplayName"] {
            #expect(info[key] as? String == AppIdentity.name)
        }
        #expect(info["CFBundleIdentifier"] as? String == FinderMenuConfiguration.suite)
        #expect(FinderMenuConfiguration.suite == "com.darkside.TAIO")
        let handlers = try #require(info["CFBundleURLTypes"] as? [[String: Any]])
        let schemes = handlers.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        let request = FinderMenuRequest(token: "sample", action: "settings", directory: "/tmp", selected: [])
        let url = try #require(request.callbackURL)
        #expect(schemes == [AppIdentity.name.lowercased()])
        #expect(url.scheme == schemes.first)
        var parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        parts.scheme = "taio"
        let old = try #require(parts.url)
        #expect(try FinderMenuRequest.decode(old, token: request.token).action == request.action)
        #expect(throws: (any Error).self) { try FinderMenuRequest.decode(old, token: "wrong") }
        parts.scheme = "unrelated"
        let foreign = try #require(parts.url)
        #expect(throws: (any Error).self) { try FinderMenuRequest.decode(foreign, token: request.token) }
    }

    @Test func captureFoldersKeepExistingExportsInPlace() throws {
        let parent = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let legacy = parent.appending(path: "TAIO", directoryHint: .isDirectory)
        let current = parent.appending(path: AppIdentity.name, directoryHint: .isDirectory)
        #expect(AppIdentity.mediaFolder(in: parent) == current)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        #expect(AppIdentity.mediaFolder(in: parent) == legacy)
        try FileManager.default.createDirectory(at: current, withIntermediateDirectories: false)
        #expect(AppIdentity.mediaFolder(in: parent) == current)
        #expect(FileManager.default.fileExists(atPath: legacy.path))
    }

    @Test func helperMessagesUseTheHostLanguage() {
        let error = "\(PowerIssue.recover.rawValue) (\(PowerIssue.command.rawValue) 42)"
        let text = ClamshellSleepController.localizedError(error)
        #expect(!text.contains("power.issue."))
        #expect(text.contains("42"))
        #expect(ClamshellSleepController.localizedError("system error") == "system error")
    }

    @Test func languageResolution() {
        #expect(L10n.resolve("ko", preferred: ["en-US"]) == "ko")
        #expect(L10n.resolve("invalid", preferred: ["fr", "ja-JP"]) == "ja")
        #expect(L10n.resolve("", preferred: ["zh-Hans-HK"]) == "zh-Hans")
        for region in ["TW", "HK", "MO"] {
            #expect(L10n.resolve(nil, preferred: ["zh-" + region]) == "zh-Hant")
        }
        #expect(L10n.resolve("", preferred: ["zh-CN"]) == "zh-Hans")
        #expect(L10n.resolve("", preferred: ["de-DE"]) == "en")
        #expect(L10n.resolve(nil, preferred: []) == "en")
    }

    @Test func resourcesMatchSourceAndPlists() throws {
        let app = try table("Sources/TAIO/Localization", "en")
        let finder = try table("Extensions/TAIOFinderSync", "en")
        let files = try FileManager.default.contentsOfDirectory(at: project.appending(path: "Sources/TAIO"),
                                                                includingPropertiesForKeys: nil)
        var used = Set(PowerIssue.allCases.map(\.rawValue))
        for url in files where url.pathExtension == "swift" {
            let source = try String(contentsOf: url, encoding: .utf8)
            let keys = Set(source.matches(of: #/(?:L10n\.tr|strings\.text)\("([^"]+)"/#).map { String($0.1) })
            if url.lastPathComponent == "FinderContextMenu.swift" { #expect(keys == Set(finder.keys)) }
            used.formUnion(keys)
        }
        #expect(used == Set(app.keys))
        let data = try Data(contentsOf: project.appending(path: "Resources/Info.plist"))
        let info = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let usage = Set(info.keys.filter { $0.hasSuffix("UsageDescription") })
        #expect(usage == Set(try table("Resources", "en", "InfoPlist").keys))
    }

    @Test(arguments: L10n.languages)
    func completeTablesAndSafeFormatArguments(language: String) throws {
        let strings = L10n.forLanguage(language)
        let app = try table("Sources/TAIO/Localization", language)
        let finder = try table("Extensions/TAIOFinderSync", language)
        #expect(!finder.isEmpty)
        #expect(finder.allSatisfy { app[$0.key] == $0.value })
        for (folder, file) in [("Sources/TAIO/Localization", "Localizable"), ("Extensions/TAIOFinderSync", "Localizable"),
                               ("Resources", "InfoPlist"), ("Extensions/TAIOFinderSync", "InfoPlist")] {
            let base = try table(folder, "en", file)
            let local = try table(folder, language, file)
            #expect(Set(local.keys) == Set(base.keys))
            #expect(!local.values.contains { $0.contains("TAIO") })
            if folder == "Extensions/TAIOFinderSync", file == "InfoPlist" {
                #expect(local["CFBundleDisplayName"]?.hasPrefix(AppIdentity.name) == true)
            }
            for (key, value) in local {
                let expected = try #require(base[key])
                func slots(_ s: String) -> [String] {
                    s.matches(of: #/%[1-9]\d*\$@/#).map { String($0.0) }.sorted()
                }
                #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(language) \(key)")
                #expect(slots(expected) == slots(value), "\(language) \(key)")
                if !slots(expected).isEmpty {
                    #expect(!value.replacing(#/%[1-9]\d*\$@|%%/#, with: "").contains("%"), "\(language) \(key)")
                } else if file == "Localizable" {
                    #expect(strings.text(key) == value, "\(language) \(key)")
                }
            }
        }
        let name = "100% %@ %1$@ 文書"
        #expect(strings.text("copy.to", name).contains(name))
        #expect(strings.text("permissions.progress", "42", "98").contains("98"))
    }

    @Test @MainActor func finderUsesHostLanguageWithoutChangingActions() throws {
        let old = Data(#"{"token":"id","roots":[],"directories":[]}"#.utf8)
        var config = try JSONDecoder().decode(FinderMenuConfiguration.self, from: old)
        #expect(config.language == nil)
        let request = FinderMenuRequest(token: "id", action: "settings", directory: "/Volumes/资料", selected: [])
        let target = NSObject()
        for (code, label) in ["zh-Hans": "复制路径", "zh-Hant": "複製路徑", "en": "Copy Path",
                              "ja": "パスをコピー", "ko": "경로 복사"] {
            config.language = code
            let menu = FinderContextMenu.make(context: request, configuration: config, target: target,
                                              selector: NSSelectorFromString("test:"))
            let item = try #require(menu.item(withTitle: label)?.representedObject as? FinderMenuRequest)
            #expect(item.action == "copyPath")
            #expect(item.directory == request.directory)
        }
    }
}
