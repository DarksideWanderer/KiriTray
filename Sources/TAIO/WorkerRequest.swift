import Foundation
import ApplicationServices

enum WorkerRequest: Codable, Sendable {
    case junk(JunkScanRequest, WorkerScratch)
    case disk(URL, [Data], WorkerScratch)
    case discover(URL?)
    case related(InstalledApplication)
    case dock(pid_t?, pid_t)
    case tab(pid_t)
    case menuEdge(pid_t)
    case menuItems([MenuBarAccessibilityReader.Application])
    case audio(Bool, pid_t)
    case recognize
    case ping(WorkerRole)

    static var usesServices: Bool {
        #if TAIO_CAPTURE_ISOLATION
        return false
        #else
        return Bundle.main.bundleURL.pathExtension == "app"
        #endif
    }

    var role: WorkerRole {
        switch self {
        case .junk: .junk
        case .disk: .disk
        case .discover, .related: .applications
        case .dock, .tab: .windows
        case .menuEdge, .menuItems: .menu
        case .audio: .audio
        case .recognize: .ocr
        case .ping(let role): role
        }
    }

    func call<T: Decodable & Sendable>(attachment: Data? = nil, limit: Duration = .seconds(60),
                                       progress: @escaping @Sendable (Data) -> Void = { _ in }) async throws -> T {
        let data: Data
        if Self.usesServices {
            let payload = try JSONEncoder().encode(self)
            data = try await WorkerSupervisor.shared.request(role, data: payload, attachment: attachment, limit: limit, progress: progress)
        } else {
            // Unbundled swift run and unit tests have no embedded XPC services.
            data = try await BackgroundWork.run { try perform(attachment: attachment, progress) }
        }
        try Task.checkCancellation()
        return try JSONDecoder().decode(T.self, from: data)
    }

    func perform(attachment: Data? = nil, _ progress: @escaping @Sendable (Data) -> Void) throws -> Data {
        let encoder = JSONEncoder()
        func read<T: Codable & Sendable>(_ operation: () throws -> T?) throws -> Data {
            let allowed = AXIsProcessTrusted()
            let value = allowed ? try operation() : nil
            return try encoder.encode(AXWorker.Reply<T>(authorized: allowed, value: value))
        }
        switch self {
        case .dock(let pid, let host):
            return try read { WindowInventory.dock(pid, host: host, scanner: ITabScanner()) }
        case .tab(let host):
            return try read { WindowInventory.tab(host: host) }
        case .menuEdge(let pid):
            return try read { MenuBarAccessibilityReader.menuRightEdge(pid: pid).map { [$0] } ?? [] }
        case .menuItems(let apps):
            return try read { try MenuBarAccessibilityReader.items(in: apps) }
        case .audio(let mixer, let host):
            return try encoder.encode(AudioInventory.read(mixer: mixer, host: host))
        case .recognize:
            // The original pixels never enter JSON, a temporary file, or argv.
            guard let attachment else { throw CocoaError(.fileReadCorruptFile) }
            return try encoder.encode(TextRecognition.recognize(attachment))
        case .ping: return try encoder.encode(getpid())
        case .junk(let request, let scratch):
            let plan = try request.folder.map { JunkLocations.Plan(roots: [.init(url: $0, kind: nil)]) }
                ?? request.locations.discover()
            let index = try JunkIndex.build(plan: plan, file: scratch.file, cutoff: request.cutoff,
                                           minimumBytes: request.minimum, kinds: request.kinds, running: request.running) { value in
                if let data = try? JSONEncoder().encode(value) { progress(data) }
            }
            return try encoder.encode(index.manifest)
        case .disk(let url, let bookmarks, let scratch):
            let lease = FinderAccessLease(bookmarks: bookmarks)
            defer { withExtendedLifetime(lease) {} }
            let (root, skipped) = try DiskScanner.scanSynchronously(url) { progress(Data()) }
            try DiskSnapshot.write(root, to: scratch.file) { progress(Data()) }
            return try encoder.encode(skipped)
        case .discover(let extra):
            return try encoder.encode(ApplicationsStore.listApplications(extra: extra) {
                try ApplicationsStore.discoverApplications()
            })
        case .related(let app):
            var skipped = [String]()
            let files = try ApplicationsStore.findRelatedFiles(for: app, skipped: &skipped)
            return try encoder.encode(RelatedFilesResult(files: files, skipped: skipped))
        }
    }
}
