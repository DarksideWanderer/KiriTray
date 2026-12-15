import CArchive
import Foundation

/// Use macOS libarchive directly. Passwords never enter process arguments,
/// terminal prompts or preference storage. Publish only after a full read.
enum PasswordZIP {
    private static let chunk = 128 * 1024
    private static let invalid = ArchiveEngine.Failure(message: L10n.tr("corrupt.or.unsupported.zip"))
    private static let wrong = ArchiveEngine.Failure(message: L10n.tr("wrong.password.or.damaged.zip.nothing.extracted"))
    private static let unsupported = ArchiveEngine.Failure(message: L10n.tr("aes.256.zip.failed.no.plain.archive.created"))

    static func create(items: [URL], to destination: URL, password: String,
                       level: Int, keepParent: Bool) async throws -> URL {
        try await ArchiveGate.shared.run {
            guard !items.isEmpty, !password.isEmpty, !password.utf8.contains(0) else { throw unsupported }
            guard Set(items.map { $0.lastPathComponent.lowercased() }).count == items.count,
                  !items.contains(where: { FinderFileOperations.isInside(destination, directory: $0) }) else {
                throw ArchiveEngine.Failure(message: L10n.tr("avoid.duplicate.names.and.saving.inside.the.source"))
            }
            for item in items { try await FinderFileOperations.prepareCloudRead(item) }
            return try await ArchiveEngine.stage(destination) { _, result in
                try await BackgroundWork.run {
                    try write(items, to: result, password: password, level: level, keepParent: keepParent)
                }
            }
        }
    }

    private static func write(_ items: [URL], to output: URL, password: String, level: Int, keepParent: Bool) throws {
        guard let writer = archive_write_new() else { throw unsupported }
        defer { archive_write_free(writer) }
        let options = "zip:encryption=aes256,zip:compression-level=\(min(9, max(1, level)))"
        guard archive_write_set_format_zip(writer) == 0, archive_write_set_options(writer, options) == 0,
              archive_write_set_passphrase(writer, password) == 0,
              archive_write_open_filename(writer, output.path) == 0 else { throw unsupported }
        var files = 0
        func add(_ url: URL, as name: String) throws {
            try Task.checkCancellation()
            guard ArchiveEngine.validEntry(name), let info = FileSnapshot(url), let entry = archive_entry_new() else {
                throw ArchiveEngine.Failure(message: L10n.tr("encrypted.zip.accepts.readable.regular.files.and.folders"))
            }
            defer { archive_entry_free(entry) }
            archive_entry_set_pathname(entry, name)
            archive_entry_set_mode(entry, mode_t(info.directory ? S_IFDIR | 0o755 : S_IFREG | 0o644))
            archive_entry_set_size(entry, info.directory ? 0 : info.bytes)
            archive_entry_set_mtime(entry, info.modified, info.nanos)
            guard archive_write_header(writer, entry) == 0 else { throw unsupported }
            if !info.directory {
                let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                defer { try? handle.close() }
                var total: Int64 = 0
                while let data = try handle.read(upToCount: chunk), !data.isEmpty {
                    try Task.checkCancellation()
                    guard data.withUnsafeBytes({ archive_write_data(writer, $0.baseAddress, $0.count) }) == data.count
                    else { throw unsupported }
                    total += Int64(data.count)
                }
                guard total == info.bytes && FileSnapshot(url) == info else { throw ArchiveEngine.Failure(message: L10n.tr("source.changed.during.compression")) }
                files += 1
            }
            guard archive_write_finish_entry(writer) == 0 else { throw unsupported }
        }
        for item in items {
            let directory = FileSnapshot(item)?.directory == true
            let include = !directory || items.count > 1 || keepParent
            if include { try add(item, as: item.lastPathComponent) }
            guard directory else { continue }
            // Directory enumeration returns physical paths, even for /var and /tmp.
            guard let physical = realpath(item.path, nil) else { throw CocoaError(.fileReadUnknown) }
            let base = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
            free(physical)
            var unreadable = false
            guard let children = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil,
                                                               errorHandler: { _, _ in unreadable = true; return false })
            else { throw CocoaError(.fileReadNoPermission) }
            for case let file as URL in children {
                guard file.path.hasPrefix(base.path + "/") else { throw ArchiveEngine.Failure(message: L10n.tr("cannot.verify.relative.path")) }
                let relative = String(file.path.dropFirst(base.path.count + 1))
                try add(file, as: include ? item.lastPathComponent + "/" + relative : relative)
            }
            guard !unreadable else { throw CocoaError(.fileReadNoPermission) }
        }
        guard files > 0, archive_write_close(writer) == 0, try encrypted(output, requireAll: true) else { throw unsupported }
    }

    private static func visit(_ url: URL, password: String = "",
                              body: (OpaquePointer, OpaquePointer) throws -> Void) throws {
        guard !password.utf8.contains(0), let reader = archive_read_new() else { throw invalid }
        defer { archive_read_free(reader) }
        guard archive_read_support_format_zip(reader) == 0,
              password.isEmpty || archive_read_add_passphrase(reader, password) == 0,
              archive_read_open_filename(reader, url.path, chunk) == 0 else { throw invalid }
        var entry: OpaquePointer?
        while true {
            try Task.checkCancellation()
            let status = archive_read_next_header(reader, &entry)
            if status == 1 { break } // ARCHIVE_EOF
            guard status == 0, let entry else { throw invalid }
            try body(reader, entry)
        }
    }

    static func encrypted(_ url: URL, requireAll: Bool = false) throws -> Bool {
        var found = false
        try visit(url) { _, entry in
            if archive_entry_is_encrypted(entry) != 0 {
                found = true
            } else if requireAll && archive_entry_filetype(entry) == S_IFREG {
                throw unsupported
            }
        }
        return found
    }

    static func extract(_ source: URL, to output: URL, password: String) throws {
        guard !password.isEmpty else { throw ArchiveEngine.Failure(message: L10n.tr("encrypted.zip.enter.password.and.retry")) }
        var buffer = [UInt8](repeating: 0, count: chunk)
        try visit(source, password: password) { reader, entry in
            let kind = archive_entry_filetype(entry)
            guard let raw = archive_entry_pathname(entry), let name = String(validatingUTF8: raw),
                  ArchiveEngine.validEntry(name), archive_entry_hardlink(entry) == nil,
                  kind == S_IFREG || kind == S_IFDIR else {
                throw ArchiveEngine.Failure(message: L10n.tr("invalid.path.link.or.special.file.in.encrypted"))
            }
            let url = output.appendingPathComponent(name)
            let folder = kind == S_IFDIR ? url : url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard kind != S_IFDIR else { return }
            let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            while true {
                try Task.checkCancellation()
                let size = buffer.withUnsafeMutableBytes { archive_read_data(reader, $0.baseAddress, $0.count) }
                guard size >= 0 else { throw wrong }
                if size == 0 { break }
                try handle.write(contentsOf: buffer.prefix(size))
            }
            try handle.close()
        }
    }
}
