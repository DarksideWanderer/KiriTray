import Foundation
import Darwin
import CoreServices

struct FinderSelectionContext: Sendable {
    let directory: String
    let selected: [String]
}

enum FinderContextReader {
    // Called only after an explicit menu gesture or an authorization request.
    // The consent dialog has its own lifetime, separate from Finder's I/O timeout.
    static func authorizeFinder() throws {
        let finder = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder")
        let status = AEDeterminePermissionToAutomateTarget(finder.aeDesc, typeWildCard, typeWildCard, true)
        if status != noErr { throw failure(status) }
    }

    static func failure(_ code: Int32) -> NSError {
        let message: String
        switch code {
        case -1743, -1744:
            message = "请在系统设置的“隐私与安全性 → 自动化”中允许 TAIO 控制 Finder，然后重新使用备用菜单。"
        case -1712:
            message = "Finder 响应超时。请等待当前目录载入，检查网络盘连接后重试。"
        case -1700, -1728:
            message = "无法取得当前目录或选中项目的文件路径。请打开实际文件夹后重试。"
        case -600:
            message = "Finder 尚未运行，请打开 Finder 后重试。"
        default:
            message = "无法读取 Finder 当前目录和选区（错误码 \(code)）。"
        }
        return NSError(domain: "TAIO.Finder", code: Int(code), userInfo: [NSLocalizedDescriptionKey: message])
    }

    /// osascript runs outside TAIO: a stalled Finder must not block the event tap/main actor.
    static func read() throws -> FinderSelectionContext {
        try Task.checkCancellation()
        try authorizeFinder()
        try Task.checkCancellation()
        let script = """
        try
        with timeout of 2 seconds
            tell application "Finder"
                if (count of Finder windows) is 0 then
                    set folderPath to POSIX path of (path to desktop folder)
                else
                    set folderPath to POSIX path of (target of front Finder window as alias)
                end if
                set resultText to folderPath
                set selectedItems to get selection
                repeat with i from 1 to (count of selectedItems)
                    if i > \(FinderMenuRequest.maximumSelection + 1) then exit repeat
                    set resultText to resultText & (ASCII character 0) & POSIX path of (item i of selectedItems as alias)
                end repeat
                return resultText
            end tell
        end timeout
        on error number errorNumber
            return "!" & (errorNumber as text)
        end try
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        // Bound the complete request as well as each individual Apple event.
        let deadline = DispatchWorkItem {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3, execute: deadline)
        defer { deadline.cancel() }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try Task.checkCancellation()
        if process.terminationReason == .uncaughtSignal { throw failure(-1712) }
        guard process.terminationStatus == 0 else { throw failure(process.terminationStatus) }
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> FinderSelectionContext {
        guard var text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
        // osascript appends one newline; whitespace can be part of a real filename.
        if text.hasSuffix("\n") { text.removeLast() }
        if text.first == "!", let code = Int32(text.dropFirst()) { throw failure(code) }
        let paths = text.components(separatedBy: "\0")
        guard paths.count <= FinderMenuRequest.maximumSelection + 1 else {
            throw NSError(domain: "TAIO.Finder", code: 3, userInfo: [NSLocalizedDescriptionKey:
                "一次最多处理 \(FinderMenuRequest.maximumSelection) 项，请分批选择。"])
        }
        guard let directory = paths.first,
              paths.allSatisfy({ $0.hasPrefix("/") }) else { throw CocoaError(.fileReadCorruptFile) }
        return FinderSelectionContext(directory: directory, selected: Array(paths.dropFirst()))
    }
}
