import CoreServices
import Darwin
import Foundation

/// Finder's "delete" event is Move to Trash. It may show its own authentication UI.
/// Never send a selection, a path embedded in script text, or a related file.
enum FinderAppTrash {
    enum Failure: LocalizedError {
        case changed, automationDenied, unconfirmed, finder(Int32)

        var errorDescription: String? {
            switch self {
            case .changed: L10n.tr("the.app.or.files.changed.analyze.again")
            case .automationDenied: L10n.tr("uninstall.finder.automation")
            case .unconfirmed: L10n.tr("uninstall.finder.unconfirmed")
            case .finder(let code): L10n.tr("uninstall.finder.error", String(code))
            }
        }
    }

    static func eligible(_ file: RelatedFile) -> Bool {
        let url = file.url.standardizedFileURL
        guard file.category == .application, url.isFileURL, url.pathExtension.lowercased() == "app",
              let snapshot = file.snapshot, snapshot.directory,
              !url.path.hasPrefix("/System/"), !url.path.hasPrefix("/usr/"),
              !url.path.hasPrefix("/Volumes/"), url.path != Bundle.main.bundleURL.path,
              snapshot.device == FileSnapshot(FileManager.default.homeDirectoryForCurrentUser)?.device
        else { return false }
        return true
    }

    static func trash(_ file: RelatedFile) async throws {
        try await BackgroundWork.run {
            guard eligible(file), FileSnapshot(file.url) == file.snapshot else { throw Failure.changed }
            let finder = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder")
            // This is the only point that may request Finder automation. The user
            // has explicitly chosen Finder after the normal move was refused.
            let status = AEDeterminePermissionToAutomateTarget(
                finder.aeDesc, AEEventClass(kAECoreSuite), AEEventID(kAEDelete), true
            )
            try check(status)
            try Task.checkCancellation()
            let trash = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".Trash")
            try moveAndVerify(file, trash: trash) { url in
                try sendToFinder(url)
            }
        }
    }

    // Pass the single path as an argument, never as part of the script.
    // Finder.sdef defines this operation as moving the item to the Trash.
    static let script = """
    on run argv
        if (count of argv) is not 1 then return "-1700"
        try
            set chosenApp to (POSIX file (item 1 of argv)) as alias
            with timeout of 120 seconds
                tell application id "com.apple.finder" to delete chosenApp
            end timeout
            return "0"
        on error number codeNumber
            return codeNumber as text
        end try
    end run
    """

    private static func sendToFinder(_ url: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script, url.path]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let deadline = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 125, execute: deadline)
        defer { deadline.cancel() }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, process.terminationReason == .exit,
              let code = Int32(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        else { throw Failure.unconfirmed }
        try check(code)
    }

    static func check(_ status: Int32) throws {
        switch status {
        case noErr: return
        case -128: throw CancellationError()
        case -1743, -1744: throw Failure.automationDenied
        case -1712: throw Failure.unconfirmed
        default: throw Failure.finder(status)
        }
    }

    /// Follow the original directory across a rename. An absent source alone
    /// could mean someone else moved it. Never enumerate or empty the Trash.
    static func moveAndVerify(_ file: RelatedFile, trash: URL, send: (URL) throws -> Void) throws {
        let url = file.url.standardizedFileURL
        guard eligible(file), url.resolvingSymlinksInPath().path == url.path else { throw Failure.changed }
        let fd = open(url.path, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.changed }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, FileSnapshot(info) == file.snapshot,
              FileSnapshot(url) == file.snapshot else { throw Failure.changed }
        try send(url)
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &path) == 0,
              URL(fileURLWithPath: String(cString: path)).deletingLastPathComponent().standardizedFileURL.path == trash.standardizedFileURL.path,
              lstat(url.path, &info) != 0, errno == ENOENT else { throw Failure.unconfirmed }
    }
}
