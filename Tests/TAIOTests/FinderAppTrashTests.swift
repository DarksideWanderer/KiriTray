import Foundation
import Testing
@testable import TAIO

struct FinderAppTrashTests {
    enum Route: CaseIterable { case direct, finder, cancelled, denied, unknown, stale, changed, replaced, differentApp }

    @Test(arguments: Route.allCases) @MainActor
    func retryOnlyTheConfirmedSelection(_ route: Route) async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: root) }
        let app = InstalledApplication(id: "trial", name: "Trial", url: root.appending(path: "Trial.app"),
                                       version: "1", bundleIdentifier: "example.trial")
        try fm.createDirectory(at: app.url, withIntermediateDirectories: true)
        let prefs = root.appending(path: "Trial.plist")
        try Data([2]).write(to: prefs)
        let files = [RelatedFile(url: app.url, category: .application, size: 1, confidence: 100),
                     RelatedFile(url: prefs, category: .preferences, size: 1, confidence: 100)]
        var calls = [[URL]]()
        var handedOff = [RelatedFile]()
        let store = ApplicationsStore(recycle: { urls in
            calls.append(urls)
            if calls.count == 1 { return ([:], CocoaError(.fileWriteNoPermission)) }
            return (Dictionary(uniqueKeysWithValues: urls.map { ($0, $0) }), nil)
        }, finderTrash: { file in
            handedOff.append(file)
            switch route {
            case .cancelled: throw CancellationError()
            case .denied: throw FinderAppTrash.Failure.automationDenied
            case .unknown: throw FinderAppTrash.Failure.unconfirmed
            case .replaced: try Data([3, 4]).write(to: prefs)
            default: break
            }
        }, discover: { [app] }, findRelated: { _ in files })
        store.analyze(app)
        for _ in 0..<200 where store.isLoading { try await Task.sleep(for: .milliseconds(10)) }
        try #require(store.selectedIDs.count == 2 && !store.isLoading)
        let initial: Error? = await withCheckedContinuation { continuation in
            store.uninstall(app) { continuation.resume(returning: $0) }
        }
        let request = try #require((initial as? AppRemovalFailure)?.retry)
        #expect(request.canUseFinder)
        #expect(calls == [[app.url]])
        #expect(handedOff.isEmpty)
        switch route {
        case .changed: store.selectedIDs.remove(files[1].id)
        case .stale: try Data([1]).write(to: app.url.appending(path: "changed"))
        case .differentApp: store.clearAnalysis()
        default: break
        }
        func perform() async -> Error? {
            await withCheckedContinuation { continuation in
                store.retryRemoval(request, viaFinder: route != .direct) { continuation.resume(returning: $0) }
            }
        }
        let result = await perform()
        let failure = result as? AppRemovalFailure
        #expect(!store.isMoving)
        switch route {
        case .direct:
            #expect(handedOff.isEmpty)
            #expect(calls == [[app.url], [app.url], [prefs]])
            #expect(result == nil)
        case .finder:
            #expect(handedOff == [files[0]])
            #expect(calls == [[app.url], [prefs]])
            #expect(store.applications.isEmpty && result == nil)
        case .cancelled, .denied, .unknown:
            #expect(handedOff == [files[0]])
            #expect(calls == [[app.url]])
            #expect(store.applications == [app])
            #expect(store.selectedIDs == Set(files.map(\.id)))
            #expect(failure?.retry == nil)
            #expect(failure?.permission == (route == .denied ? .automation : nil))
            #expect((result == nil) == (route == .cancelled))
        case .replaced:
            #expect(handedOff == [files[0]])
            #expect(calls == [[app.url]])
            #expect(failure?.appMoved == true)
        case .changed, .stale, .differentApp:
            #expect(handedOff.isEmpty)
            #expect(calls == [[app.url]])
            #expect(result != nil)
        }
        let before = (calls, handedOff)
        let replay = await perform()
        #expect(replay != nil)
        #expect(calls == before.0 && handedOff == before.1)
    }

    enum Destination: CaseIterable { case trash, elsewhere, noMove, replaced }

    @Test(arguments: Destination.allCases)
    func verifyDirectoryIdentity(_ destination: Destination) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: root) }
        let app = root.appending(path: "A 'quoted' 应用.app", directoryHint: .isDirectory)
        let trash = root.appending(path: "MockTrash", directoryHint: .isDirectory)
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        let file = RelatedFile(url: app, category: .application, size: 1, confidence: 100)
        let other = RelatedFile(url: app, category: .support, size: 1, confidence: 100)
        #expect(!FinderAppTrash.eligible(other))
        var invoked = false
        func move() throws {
            try FinderAppTrash.moveAndVerify(file, trash: trash) { url in
                invoked = true
                #expect(url.path == app.path)
                switch destination {
                case .noMove: break
                case .elsewhere: try fm.moveItem(at: url, to: root.appending(path: "Other.app"))
                case .trash, .replaced:
                    try fm.moveItem(at: url, to: trash.appending(path: "Renamed.app"))
                    if destination == .replaced { try fm.createDirectory(at: url, withIntermediateDirectories: false) }
                }
            }
        }
        if destination == .trash { try move() }
        else { #expect(throws: FinderAppTrash.Failure.self) { try move() } }
        #expect(invoked)
    }

    @Test func finderResponsesDoNotRequestAppManagementAgain() throws {
        try FinderAppTrash.check(0)
        #expect(throws: CancellationError.self) { try FinderAppTrash.check(-128) }
        for status: Int32 in [-1743, -1744, -1712, -54] {
            do {
                try FinderAppTrash.check(status)
                Issue.record("Finder error treated as success")
            } catch FinderAppTrash.Failure.automationDenied { #expect(status == -1743 || status == -1744) }
            catch FinderAppTrash.Failure.unconfirmed { #expect(status == -1712) }
            catch FinderAppTrash.Failure.finder(let actual) { #expect(actual == -54) }
        }
    }
}
