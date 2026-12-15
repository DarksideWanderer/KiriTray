import AppKit
import Foundation

struct FinderFolderGrant: Codable, Identifiable {
    let id: UUID
    var path: String
    var bookmark: Data
}

@MainActor
final class FinderFileAccess: ObservableObject {
    @Published private(set) var grants: [FinderFolderGrant] = []
    var onGrantsChanged: (() -> Void)?
    @Published var message: String?
    private let key = "TAIO.Finder.folderGrants.v1"
    init() {
        if let data = UserDefaults.standard.data(forKey: key), let saved = try? JSONDecoder().decode([FinderFolderGrant].self, from: data) { grants = saved }
    }
    @discardableResult func authorize(suggested: URL? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.directoryURL = suggested; panel.prompt = L10n.tr("authorize.folder")
        panel.message = L10n.tr("choose.where.taio.can.create.copy.or.move")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do { try remember(url); message = L10n.tr("folder.access.saved", "\(url.path)"); return url }
        catch { message = L10n.tr("cannot.save.folder.access", "\(error.localizedDescription)"); return nil }
    }
    func remember(_ url: URL) throws {
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        let data = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        grants.removeAll { $0.path == url.path }
        grants.append(FinderFolderGrant(id: UUID(), path: url.path, bookmark: data))
        persist()
    }
    func remove(_ grant: FinderFolderGrant) { grants.removeAll { $0.id == grant.id }; persist() }
    func status(_ grant: FinderFolderGrant) -> String {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: grant.bookmark, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) else { return L10n.tr("invalid.grant.select.the.folder.again") }
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        if stale { return L10n.tr("grant.expired.select.the.folder.again") }
        guard FileManager.default.fileExists(atPath: url.path) else { return L10n.tr("folder.unmounted.or.unavailable") }
        return FileManager.default.isWritableFile(atPath: url.path) ? L10n.tr("writable.provider.manages.cloud.sync") : L10n.tr("cannot.write.check.disk.and.system.access")
    }
    private func persist() {
        if let data = try? JSONEncoder().encode(grants) { UserDefaults.standard.set(data, forKey: key) }
        onGrantsChanged?()
    }
}

/// Retains scoped resources for the entire coordinated operation, including async downloads.
final class FinderAccessLease {
    private var urls: [URL] = []
    init(bookmarks: [Data]) {
        for data in bookmarks {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale), !stale,
               url.startAccessingSecurityScopedResource() { urls.append(url) }
        }
    }
    deinit { urls.forEach { $0.stopAccessingSecurityScopedResource() } }
}

enum FinderFileOperations {
    static func isInside(_ url: URL, directory: URL) -> Bool {
        let child = url.standardizedFileURL.resolvingSymlinksInPath().path
        let parent = directory.standardizedFileURL.resolvingSymlinksInPath().path
        return child == parent || child.hasPrefix(parent == "/" ? "/" : parent + "/")
    }
    static func create(at destination: URL, contents: Data, template: URL? = nil) throws {
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        var operationError: Error?
        coordinator.coordinate(writingItemAt: destination, options: [], error: &coordinationError) { url in
            do {
                try Task.checkCancellation()
                if let template { try FileManager.default.copyItem(at: template, to: url) }
                else { try contents.write(to: url, options: .withoutOverwriting) }
            } catch { operationError = error }
        }
        if let error = coordinationError ?? operationError as NSError? { throw error }
    }
    static func createInDirectory(_ directory: URL, fileName: String, contents: Data, template: URL? = nil) throws -> URL {
        guard !fileName.isEmpty, !fileName.contains("/"), !fileName.contains("\0"), fileName != ".", fileName != ".." else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let name = fileName as NSString
        let ext = name.pathExtension
        let stem = ext.isEmpty ? fileName : name.deletingPathExtension
        for index in 1...10_000 {
            try Task.checkCancellation()
            let numbered = index == 1 ? fileName : "\(stem) \(index)" + (ext.isEmpty ? "" : ".\(ext)")
            let destination = directory.appendingPathComponent(numbered)
            do {
                // The exclusive write/copy handles another creator winning this name too.
                try create(at: destination, contents: contents, template: template)
                return destination
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    static func transfer(source: URL, to directory: URL, move: Bool) throws -> URL {
        let target = directory.appendingPathComponent(source.lastPathComponent)
        guard source.standardizedFileURL != target.standardizedFileURL else { throw CocoaError(.fileWriteFileExists) }
        if (try? source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true, isInside(directory, directory: source) {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        var operationError: Error?
        if move {
            coordinator.coordinate(writingItemAt: source, options: .forMoving, writingItemAt: target, options: [], error: &coordinationError) { from, to in
                do {
                    try Task.checkCancellation()
                    try FileManager.default.moveItem(at: from, to: to)
                    coordinator.item(at: from, didMoveTo: to)
                } catch { operationError = error }
            }
        } else {
            coordinator.coordinate(readingItemAt: source, options: [], writingItemAt: target, options: [], error: &coordinationError) { from, to in
                do { try Task.checkCancellation(); try FileManager.default.copyItem(at: from, to: to) } catch { operationError = error }
            }
        }
        if let error = coordinationError ?? operationError as NSError? { throw error }
        return target
    }
    static func prepareCloudRead(_ url: URL) async throws {
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        let values = try url.resourceValues(forKeys: keys)
        guard values.isUbiquitousItem == true, values.ubiquitousItemDownloadingStatus == .notDownloaded else { return }
        try FileManager.default.startDownloadingUbiquitousItem(at: url)
        for _ in 0..<120 {
            try Task.checkCancellation()
            var fresh = url; fresh.removeAllCachedResourceValues()
            if try fresh.resourceValues(forKeys: keys).ubiquitousItemDownloadingStatus != .notDownloaded { return }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw NSError(domain: "TAIO.Finder", code: 1, userInfo: [NSLocalizedDescriptionKey: L10n.tr("cloud.download.incomplete.check.your.connection.and.download")])
    }
    static func explain(_ error: Error, path: String) -> String {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain && [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(error.code) {
            return L10n.tr("access.denied.grant.folder.access.in.context.menu", "\(path)")
        }
        if error.domain == NSCocoaErrorDomain && error.code == NSFileWriteVolumeReadOnlyError { return L10n.tr("read.only.disk", "\(path)") }
        if error.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) { return L10n.tr("missing.file.folder.or.mount", "\(path)") }
        if error.domain == NSCocoaErrorDomain && error.code == NSFileWriteOutOfSpaceError { return L10n.tr("disk.full", "\(path)") }
        if error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError { return L10n.tr("destination.exists.original.kept", "\(path)") }
        return "\(path)\n\(error.localizedDescription)"
    }
}
