import Foundation

enum WorkerRequest: Codable, Sendable {
    case junk(JunkScanRequest, WorkerScratch)
    case disk(URL, [Data], WorkerScratch)
    case discover(URL?)
    case related(InstalledApplication)
    case ping(WorkerRole)

    var role: WorkerRole {
        switch self {
        case .junk: .junk
        case .disk: .disk
        case .discover, .related: .applications
        case .ping(let role): role
        }
    }

    func call<T: Decodable & Sendable>(limit: Duration = .seconds(60),
                                       progress: @escaping @Sendable (Data) -> Void = { _ in }) async throws -> T {
        let data: Data
        if Bundle.main.bundleURL.pathExtension == "app" {
            let payload = try JSONEncoder().encode(self)
            data = try await WorkerSupervisor.shared.request(role, data: payload, limit: limit, progress: progress)
        } else {
            // Unbundled swift run and unit tests have no embedded XPC services.
            data = try await BackgroundWork.run { try perform(progress) }
        }
        try Task.checkCancellation()
        return try JSONDecoder().decode(T.self, from: data)
    }

    func perform(_ progress: @escaping @Sendable (Data) -> Void) throws -> Data {
        let encoder = JSONEncoder()
        switch self {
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
