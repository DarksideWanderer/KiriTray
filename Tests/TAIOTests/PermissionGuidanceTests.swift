import Foundation
import Testing
@testable import TAIO

struct PermissionGuidanceTests {
    @Test @MainActor func everyPermissionHasContextAndAnAction() {
        let covered = Set(AppSection.allCases.flatMap(\.permissionGuide))
        #expect(covered == Set(PermissionID.allCases))
        #expect(AppSection.applications.permissionGuide == [.appManagement, .filesAndFolders, .automation])
        #expect(AppSection.sound.permissionGuide == [.systemAudio])
        for id in PermissionID.allCases {
            let descriptor = PermissionCenter.descriptor(for: id)
            #expect(!descriptor.purpose.isEmpty)
            #expect(!descriptor.settingsPath.isEmpty)
            #expect(!PermissionCenter.settingsURLs(for: id).isEmpty)
            if descriptor.canRequestInApp {
                #expect([PermissionID.accessibility, .inputMonitoring, .screenRecording, .microphone, .bluetooth].contains(id))
            }
        }
        // The .systempreferences scheme uses an opaque resource specifier.
        #expect(PermissionCenter.settingsURLs(for: .appManagement).first?.absoluteString ==
                "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AppBundles")
        #expect(PermissionCenter.settingsURLs(for: .systemAudio) == PermissionCenter.settingsURLs(for: .screenRecording))
    }

    @Test @MainActor func mixerWaitsForOptInWithoutStartingHardware() throws {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let store = SoundStore(preferences: defaults)
        store.activate()
        defer { store.shutdown() }
        #expect(!store.automatic)
        #expect(!store.observing)
        #expect(store.mixes.isEmpty)
        #expect(defaults.object(forKey: "TAIO.sound.automatic") == nil)
    }

    @Test func denialDetectionUsesErrorCodesAndRespectsCancellation() {
        let posix = NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))
        let wrapped = NSError(domain: "test", code: 0, userInfo: [NSUnderlyingErrorKey: posix])
        #expect(PermissionID.isAccessDenied(wrapped))
        #expect(PermissionID.isAccessDenied(CocoaError(.fileWriteNoPermission)))
        #expect(PermissionID.isAccessDenied(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))))
        #expect(!PermissionID.isAccessDenied(CocoaError(.userCancelled, userInfo: [NSUnderlyingErrorKey: posix])))
        #expect(!PermissionID.isAccessDenied(CocoaError(.fileWriteVolumeReadOnly)))
        #expect(!PermissionID.isAccessDenied(NSError(domain: "test", code: 513,
                userInfo: [NSLocalizedDescriptionKey: "permission denied"])))
        let system = RelatedFile(url: URL(fileURLWithPath: "/System/Applications/Example.app"),
                                 category: .application, size: 0, confidence: 100)
        #expect(AppRemovalFailure(file: system, movedCount: 0, error: wrapped).permission == nil)
    }

    @Test func testPreferencesAreNotUninstallCandidates() {
        #expect(ApplicationsStore.associationConfidence(candidate: "TAIO.AppOffTests.123.plist",
                bundleIdentifier: "com.example.AppOff", normalizedAppName: "appoff") == nil)
    }

    enum Scenario: CaseIterable { case denied, cancelled, incomplete, changed, partial, supportOnly, success }

    @Test(arguments: Scenario.allCases) @MainActor
    func onlyTrashConfirmedFiles(_ scenario: Scenario) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = InstalledApplication(id: "test", name: "Test", url: root.appending(path: "Test.app"),
                                       version: "1", bundleIdentifier: "test.example")
        let data = root.appending(path: "Test.plist")
        let log = root.appending(path: "Test.log")
        for url in [app.url, data, log] { try Data([1]).write(to: url) }
        let files = [
            RelatedFile(url: data, category: .preferences, size: 1, confidence: 100),
            RelatedFile(url: app.url, category: .application, size: 1, confidence: 100),
            RelatedFile(url: log, category: .logs, size: 1, confidence: 100)
        ]
        var calls = [[URL]]()
        let store = ApplicationsStore(recycle: { urls in
            calls.append(urls)
            if urls.contains(app.url) {
                switch scenario {
                case .denied: return ([:], CocoaError(.fileWriteNoPermission))
                case .cancelled: return ([:], CocoaError(.userCancelled))
                case .incomplete: return ([:], nil)
                case .changed: try? Data([2, 3]).write(to: data)
                default: break
                }
            } else if scenario == .partial || scenario == .supportOnly {
                return ([data: data], CocoaError(.fileWriteNoPermission))
            }
            return (Dictionary(uniqueKeysWithValues: urls.map { ($0, $0) }), nil)
        }, discover: { [app] }, findRelated: { _ in files })
        store.analyze(app)
        for _ in 0..<200 where store.isLoading { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!store.isLoading && store.selectedIDs.count == 3)
        if scenario == .supportOnly { store.selectedIDs.remove(files[1].id) }
        let error: Error? = await withCheckedContinuation { continuation in
            store.uninstall(app) { continuation.resume(returning: $0) }
        }
        let failure = error as? AppRemovalFailure
        #expect(!store.isMoving)
        switch scenario {
        case .denied, .cancelled, .incomplete:
            #expect(calls == [[app.url]])
            #expect(store.selectedIDs.count == 3)
            #expect(store.applications == [app])
            #expect(failure?.target == app.url)
            #expect(failure?.appMoved == false)
            #expect(failure?.permission == (scenario == .denied ? .appManagement : nil))
        case .changed:
            #expect(calls == [[app.url]])
            #expect(failure?.appMoved == true)
            #expect(failure?.permission == nil)
            #expect(store.selectedIDs.count == 2)
        case .supportOnly, .partial:
            #expect(calls == (scenario == .partial ? [[app.url], [data, log]] : [[data, log]]))
            #expect(failure?.permission == .filesAndFolders)
            #expect(failure?.target == log)
            #expect(failure?.appMoved == (scenario == .partial))
            #expect(failure?.movedCount == (scenario == .partial ? 2 : 1))
            #expect(store.selectedIDs == [files[2].id])
            #expect(store.applications.isEmpty == (scenario == .partial))
        case .success:
            #expect(error == nil)
            #expect(calls == [[app.url], [data, log]])
            #expect(store.selectedIDs.isEmpty)
            #expect(store.applications.isEmpty)
        }
    }
}
