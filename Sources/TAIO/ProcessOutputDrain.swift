import Foundation

/// Drain diagnostics while a child runs so a full pipe cannot stall compression/GIF export.
final class ProcessOutputDrain: @unchecked Sendable {
    let pipe = Pipe()
    private let group = DispatchGroup()
    private var tail = Data()
    private let limit: Int

    init(limit: Int = 64 * 1_024) {
        self.limit = max(0, limit)
        group.enter()
        DispatchQueue.global(qos: .utility).async { [self] in
            defer { group.leave() }
            while let data = try? pipe.fileHandleForReading.read(upToCount: 8_192), !data.isEmpty {
                tail.append(data)
                if tail.count > self.limit { tail.removeFirst(tail.count - self.limit) }
            }
        }
    }

    /// Call if Process.run() throws: no child exists to close the writing end.
    func launchFailed() { try? pipe.fileHandleForWriting.close() }

    // Blocking all cooperative workers on group.wait starves pipe readers
    // when several commands finish together. Suspend the task instead.
    func result() async -> String {
        await withCheckedContinuation { continuation in
            group.notify(queue: .global(qos: .utility)) { [self] in
                continuation.resume(returning: String(decoding: tail, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }

    /// Only call from a worker/termination handler after the child has exited.
    func finish() -> String {
        group.wait()
        return String(decoding: tail, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func run(_ tool: String, arguments: [String], directory: URL? = nil, output: URL? = nil, input: Data? = nil) async throws -> (Int32, String) {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        if let input {
            // Preload only a small prompt response, then close the pipe so
            // a tool that rejects it never waits for interactive input.
            guard input.count < 4096 else { throw CocoaError(.fileWriteUnknown) }
            let pipe = Pipe()
            try pipe.fileHandleForWriting.write(contentsOf: input)
            try pipe.fileHandleForWriting.close()
            process.standardInput = pipe.fileHandleForReading
        } else { process.standardInput = FileHandle.nullDevice }
        let file: FileHandle?
        if let output {
            try Data().write(to: output, options: .withoutOverwriting)
            file = try FileHandle(forWritingTo: output)
        } else { file = nil }
        defer { try? file?.close() }
        process.standardOutput = file ?? FileHandle.nullDevice
        let diagnostics = ProcessOutputDrain()
        process.standardError = diagnostics.pipe
        return try await withTaskCancellationHandler {
            let status: Int32 = try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { child in continuation.resume(returning: child.terminationStatus) }
                do {
                    try process.run()
                    if Task.isCancelled && process.isRunning { process.terminate() }
                } catch {
                    process.terminationHandler = nil
                    diagnostics.launchFailed()
                    continuation.resume(throwing: error)
                }
            }
            let message = await diagnostics.result()
            try Task.checkCancellation()
            return (status, message)
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}
