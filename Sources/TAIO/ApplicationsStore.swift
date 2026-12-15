import AppKit
import Foundation

struct InstalledApplication: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let url: URL
    let version: String
    let bundleIdentifier: String
}

enum RelatedFileCategory: String, Codable, CaseIterable, Sendable {
    case application, container, support, preferences, caches, logs, savedState, launchAgent

    var title: String {
        switch self {
        case .application: L10n.tr("app.bundle")
        case .container: L10n.tr("container")
        case .support: L10n.tr("support.files")
        case .preferences: L10n.tr("preferences")
        case .caches: L10n.tr("caches")
        case .logs: L10n.tr("logs")
        case .savedState: L10n.tr("saved.state")
        case .launchAgent: L10n.tr("background.items")
        }
    }
}

struct RelatedFile: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    let url: URL
    let category: RelatedFileCategory
    let size: Int64
    let confidence: Int
    let snapshot: FileSnapshot?

    init(url: URL, category: RelatedFileCategory, size: Int64, confidence: Int) {
        id = UUID()
        self.url = url
        self.category = category
        self.size = size
        self.confidence = confidence
        snapshot = FileSnapshot(url)
    }

    func reason(for app: InstalledApplication, multipleInstalls: Bool) -> String {
        if category == .application { return L10n.tr("selected.installation") }
        if url.deletingLastPathComponent().lastPathComponent == "Group Containers" { return L10n.tr("container.may.be.shared.by.other.apps") }
        if multipleInstalls { return L10n.tr("may.be.shared.by.installed.versions") }
        if confidence >= 90 { return L10n.tr("exact.identifier.match") }
        if url.lastPathComponent.lowercased().hasPrefix(app.bundleIdentifier.lowercased() + ".") {
            return L10n.tr("identifier.prefix.only")
        }
        return L10n.tr("similar.name.only")
    }
}

struct AppRemovalRetry: Identifiable {
    let id = UUID()
    let application: InstalledApplication
    let selection: Set<UUID>
    let canUseFinder: Bool
    fileprivate let analysisID: UUID
}

struct AppRemovalFailure: LocalizedError {
    var retry: AppRemovalRetry?
    let target: URL
    let permission: PermissionID?
    let movedCount: Int
    let appMoved: Bool
    let underlying: Error?

    init(file: RelatedFile, movedCount: Int, appMoved: Bool = false, error: Error?) {
        self.appMoved = appMoved
        target = file.url
        self.movedCount = movedCount
        underlying = error
        let path = file.url.standardizedFileURL.path
        if let failure = error as? FinderAppTrash.Failure {
            if case .automationDenied = failure { permission = .automation } else { permission = nil }
        } else if let error, PermissionID.isAccessDenied(error), !path.hasPrefix("/System/"), !path.hasPrefix("/usr/") {
            permission = file.category == .application ? .appManagement : .filesAndFolders
        } else {
            permission = nil
        }
    }

    var title: String {
        if appMoved { return L10n.tr("permission.uninstall.partial") }
        if permission == .appManagement { return L10n.tr("permission.uninstall.blocked") }
        return L10n.tr("uninstall.failed")
    }

    var errorDescription: String? {
        var lines = [target.path]
        if !appMoved && (movedCount > 0 || underlying == nil) {
            lines.append(L10n.tr("moved.the.rest.were.left.in.place.analyze", "\(movedCount)"))
        }
        if permission == .appManagement {
            lines.append(L10n.tr("permission.uninstall.denied"))
        } else if permission == .filesAndFolders {
            lines.append(L10n.tr("permission.file.denied"))
        } else if let underlying {
            lines.append(underlying.localizedDescription)
        }
        return lines.joined(separator: "\n\n")
    }
}

@MainActor
final class ApplicationsStore: ObservableObject {
    @Published private(set) var applications: [InstalledApplication] = []
    @Published private(set) var relatedFiles: [RelatedFile] = []
    @Published private(set) var extraDirectory: URL?
    @Published private(set) var discoveryError: String?
    @Published private(set) var skippedLocations: [String] = []
    @Published private(set) var isMoving = false
    @Published private(set) var isRefreshing = false
    @Published private(set) var isAnalyzing = false
    @Published private(set) var analyzedApplicationID: String?
    @Published private(set) var errorMessage: String?
    @Published var selectedIDs = Set<RelatedFile.ID>()

    var isLoading: Bool { isRefreshing || isAnalyzing || isMoving }

    func hasOtherInstall(_ app: InstalledApplication) -> Bool {
        applications.contains { $0.bundleIdentifier == app.bundleIdentifier && $0.id != app.id }
    }

    nonisolated static func preselect(_ files: [RelatedFile], multipleInstalls: Bool) -> Set<UUID> {
        Set(files.filter {
            $0.snapshot != nil && ($0.category == .application || (!multipleInstalls && $0.confidence >= 90))
        }.map(\.id))
    }
    private var refreshTask: Task<Void, Never>?
    private var analysisTask: Task<Void, Never>?
    private var analysisID = UUID()
    private let discover: (@Sendable () throws -> [InstalledApplication])?
    private let findRelated: (@Sendable (InstalledApplication) throws -> [RelatedFile])?

    typealias Recycler = @MainActor ([URL]) async -> (moved: [URL: URL], error: Error?)
    private let recycle: Recycler
    private let finderTrash: (RelatedFile) async throws -> Void
    private var retryID: UUID?

    init(
        recycle: @escaping Recycler = { urls in
            await withCheckedContinuation { continuation in
                NSWorkspace.shared.recycle(urls) { moved, error in
                    continuation.resume(returning: (moved, error))
                }
            }
        },
        finderTrash: @escaping (RelatedFile) async throws -> Void = FinderAppTrash.trash,
        discover: (@Sendable () throws -> [InstalledApplication])? = nil,
        findRelated: (@Sendable (InstalledApplication) throws -> [RelatedFile])? = nil
    ) {
        self.recycle = recycle
        self.finderTrash = finderTrash
        self.discover = discover
        self.findRelated = findRelated
        refresh()
    }

    func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = L10n.tr("also.scan.this.folder")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        includeDirectory(url)
    }

    func includeDirectory(_ url: URL?) {
        guard !isMoving && !isRefreshing else { return }
        extraDirectory = url
        refresh()
    }

    func refresh() {
        guard !isRefreshing, !isMoving else { return }
        isRefreshing = true
        discoveryError = nil
        let extraDirectory = self.extraDirectory
        let discover = self.discover
        refreshTask = Task {
            defer { isRefreshing = false; refreshTask = nil }
            do {
                if let discover {
                    applications = try await BackgroundWork.run {
                        try Self.listApplications(extra: extraDirectory, discover: discover)
                    }
                } else {
                    applications = try await WorkerRequest.discover(extraDirectory).call()
                }
                if let current = applications.first(where: { $0.id == analyzedApplicationID }), hasOtherInstall(current) {
                    selectedIDs = selectedIDs.intersection(Self.preselect(relatedFiles, multipleInstalls: true))
                }
            }
            catch is CancellationError { }
            catch { discoveryError = PermissionID.fileMessage(error) }
        }
    }

    func analyze(_ application: InstalledApplication) {
        clearAnalysis()
        let id = analysisID
        isAnalyzing = true
        analyzedApplicationID = application.id
        let findRelated = self.findRelated
        analysisTask = Task {
            do {
                let result: RelatedFilesResult
                if let findRelated {
                    result = try await BackgroundWork.run {
                        try RelatedFilesResult(files: findRelated(application), skipped: [])
                    }
                } else {
                    result = try await WorkerRequest.related(application).call()
                }
                let files = result.files, skipped = result.skipped
                guard analysisID == id, !Task.isCancelled else { return }
                skippedLocations = skipped
                relatedFiles = files
                selectedIDs = Self.preselect(files, multipleInstalls: hasOtherInstall(application))
            } catch is CancellationError { }
            catch {
                guard analysisID == id, !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
            }
            guard analysisID == id else { return }
            isAnalyzing = false
            analysisTask = nil
        }
    }

    func clearAnalysis() {
        analysisTask?.cancel()
        analysisTask = nil
        analysisID = UUID()
        analyzedApplicationID = nil
        isAnalyzing = false
        relatedFiles = []
        skippedLocations = []
        selectedIDs = []
        errorMessage = nil
    }

    func uninstall(_ application: InstalledApplication, completion: @escaping (Error?) -> Void) {
        uninstall(application, viaFinder: false, completion: completion)
    }

    func retryRemoval(_ request: AppRemovalRetry, viaFinder: Bool, completion: @escaping (Error?) -> Void) {
        guard retryID == request.id, request.analysisID == analysisID, request.selection == selectedIDs,
              !viaFinder || request.canUseFinder else {
            completion(FinderAppTrash.Failure.changed)
            return
        }
        retryID = nil
        uninstall(request.application, viaFinder: viaFinder, completion: completion)
    }

    private func uninstall(_ application: InstalledApplication, viaFinder: Bool, completion: @escaping (Error?) -> Void) {
        guard analyzedApplicationID == application.id, !isLoading, discoveryError == nil, applications.contains(where: { $0.id == application.id }) else {
            completion(NSError(domain: "TAIO.Applications", code: 1, userInfo: [
                NSLocalizedDescriptionKey: L10n.tr("wait.for.file.analysis.to.finish.before.uninstalling")
            ]))
            return
        }
        retryID = nil
        let confirmed = selectedIDs
        let selected = relatedFiles.filter { confirmed.contains($0.id) }
        let id = analysisID
        guard !selected.isEmpty else { completion(nil); return }
        guard let original = relatedFiles.first(where: { $0.category == .application && $0.url == application.url }),
              let originalSnapshot = original.snapshot, FileSnapshot(application.url) == originalSnapshot,
              selected.allSatisfy({ $0.snapshot != nil && FileSnapshot($0.url) == $0.snapshot }),
              !selected.contains(where: { $0.category == .application && $0.url != application.url }) else {
            completion(NSError(domain: "TAIO.Applications", code: 2, userInfo: [
                NSLocalizedDescriptionKey: L10n.tr("the.app.or.files.changed.analyze.again")
            ]))
            return
        }
        if viaFinder && (!confirmed.contains(original.id) || !FinderAppTrash.eligible(original)) {
            completion(FinderAppTrash.Failure.changed)
            return
        }
        isMoving = true
        // Never submit user data until the system confirms removal of the app.
        // Keep NSWorkspace's partial results even when it returns an error.
        let batches = [selected.filter { $0.category == .application },
                       selected.filter { $0.category != .application }]
        Task {
            var removed = Set<UUID>()
            var failure: Error?
            for batch in batches where !batch.isEmpty {
                if let changed = batch.first(where: { $0.snapshot == nil || FileSnapshot($0.url) != $0.snapshot }) {
                    let error = NSError(domain: "TAIO.Applications", code: 2, userInfo: [
                        NSLocalizedDescriptionKey: L10n.tr("the.app.or.files.changed.analyze.again")
                    ])
                    failure = AppRemovalFailure(file: changed, movedCount: removed.count,
                                                appMoved: removed.contains(original.id), error: error)
                    break
                }
                if viaFinder && batch.first?.category == .application {
                    do {
                        try await finderTrash(original)
                        removed.insert(original.id)
                        continue
                    } catch is CancellationError {
                        break
                    } catch {
                        failure = AppRemovalFailure(file: original, movedCount: 0, error: error)
                        break
                    }
                }
                let (moved, error) = await recycle(batch.map(\.url))
                let paths = Set(moved.keys.map { $0.standardizedFileURL.path })
                removed.formUnion(batch.filter { paths.contains($0.url.standardizedFileURL.path) }.map(\.id))
                let remaining = batch.filter { !removed.contains($0.id) }
                if let first = remaining.first {
                    let failedPath = (error as NSError?)?.userInfo[NSFilePathErrorKey] as? String
                    let file = remaining.first { $0.url.path == failedPath } ?? first
                    var issue = AppRemovalFailure(file: file, movedCount: removed.count,
                                                  appMoved: removed.contains(original.id), error: error)
                    if issue.permission == .appManagement, !viaFinder, removed.isEmpty,
                       analysisID == id, selectedIDs == confirmed {
                        let retry = AppRemovalRetry(application: application, selection: confirmed,
                                                    canUseFinder: FinderAppTrash.eligible(original), analysisID: id)
                        issue.retry = retry
                        retryID = retry.id
                    }
                    failure = issue
                    break
                }
                if let error { failure = error; break }
            }
            if analysisID == id {
                relatedFiles.removeAll { removed.contains($0.id) }
                selectedIDs.subtract(removed)
            }
            if removed.contains(original.id) {
                applications.removeAll { $0.id == application.id }
            }
            isMoving = false
            completion(failure)
        }
    }

    nonisolated static func listApplications(extra: URL?, discover: () throws -> [InstalledApplication]) throws -> [InstalledApplication] {
        let standard = try discover()
        guard let extra else { return standard }
        guard FileManager.default.isReadableFile(atPath: extra.path) else { throw CocoaError(.fileReadNoPermission) }
        let known = Set(standard.map(\.id))
        let others = try discoverApplications(in: [extra]).filter { !known.contains($0.id) }
        return (standard + others).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    nonisolated static func discoverApplications() throws -> [InstalledApplication] {
        let fm = FileManager.default
        let roots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            fm.homeDirectoryForCurrentUser.appending(path: "Applications", directoryHint: .isDirectory),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true)
        ]
        return try discoverApplications(in: roots)
    }

    nonisolated static func discoverApplications(in roots: [URL]) throws -> [InstalledApplication] {
        let fm = FileManager.default
        var result: [InstalledApplication] = []
        var seen = Set<String>()
        for root in roots {
            try Task.checkCancellation()
            guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isApplicationKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in enumerator where url.pathExtension.lowercased() == "app" {
                try Task.checkCancellation()
                guard let bundle = Bundle(url: url) else { continue }
                let identifier = bundle.bundleIdentifier ?? url.path
                let installation = url.resolvingSymlinksInPath().standardizedFileURL.path
                guard seen.insert(installation).inserted else { continue }
                let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? url.deletingPathExtension().lastPathComponent
                let version = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "—"
                result.append(InstalledApplication(id: installation, name: name, url: url, version: version, bundleIdentifier: identifier))
            }
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    nonisolated static func findRelatedFiles(for application: InstalledApplication, skipped: inout [String]) throws -> [RelatedFile] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let library = home.appending(path: "Library", directoryHint: .isDirectory)
        let locations: [(String, RelatedFileCategory)] = [
            ("Containers", .container), ("Group Containers", .container),
            ("Application Support", .support), ("Preferences", .preferences),
            ("Caches", .caches), ("Logs", .logs),
            ("Saved Application State", .savedState), ("LaunchAgents", .launchAgent)
        ]
        let normalizedName = application.name.lowercased().replacingOccurrences(of: " ", with: "")
        let identifier = application.bundleIdentifier.lowercased()
        var results = [RelatedFile(
            url: application.url, category: .application,
            size: try allocatedSize(of: application.url), confidence: 100
        )]
        for (relative, category) in locations {
            try Task.checkCancellation()
            let root = library.appending(path: relative, directoryHint: .isDirectory)
            let contents: [URL]
            do {
                contents = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                continue
            } catch {
                skipped.append(relative)
                continue
            }
            for url in contents {
                try Task.checkCancellation()
                guard let confidence = associationConfidence(
                    candidate: url.lastPathComponent,
                    bundleIdentifier: identifier,
                    normalizedAppName: normalizedName,
                    sharedContainer: relative == "Group Containers"
                ) else { continue }
                results.append(RelatedFile(url: url, category: category, size: try allocatedSize(of: url), confidence: confidence))
            }
        }
        return results.sorted {
            if $0.category == $1.category { return $0.size > $1.size }
            return $0.category.rawValue < $1.category.rawValue
        }
    }

    nonisolated static func associationConfidence(candidate: String, bundleIdentifier: String, normalizedAppName: String,
                                                 sharedContainer: Bool = false) -> Int? {
        let candidate = candidate.lowercased()
        let identifier = bundleIdentifier.lowercased()
        let name = normalizedAppName.lowercased().replacingOccurrences(of: " ", with: "")
        if !identifier.isEmpty {
            if candidate == identifier || candidate == identifier + ".plist" || candidate == identifier + ".savedstate" {
                return sharedContainer ? 70 : 100
            }
            // A sibling app or helper can share a prefix. Never preselect it.
            if candidate.hasPrefix(identifier + ".") { return 70 }
        }
        if name.count >= 4, candidate.replacingOccurrences(of: " ", with: "")
            .split(whereSeparator: { ".-_".contains($0) }).contains(Substring(name)) { return 70 }
        return nil
    }

    nonisolated private static func allocatedSize(of url: URL) throws -> Int64 {
        try Task.checkCancellation()
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileAllocatedSizeKey, .totalFileAllocatedSizeKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return 0 }
        if values.isDirectory != true { return Int64(values.fileAllocatedSize ?? values.totalFileAllocatedSize ?? 0) }
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else { return 0 }
        var total: Int64 = 0
        for case let child as URL in enumerator {
            try Task.checkCancellation()
            if let value = try? child.resourceValues(forKeys: keys), value.isDirectory != true {
                total += Int64(value.fileAllocatedSize ?? value.totalFileAllocatedSize ?? 0)
            }
        }
        return total
    }
}
