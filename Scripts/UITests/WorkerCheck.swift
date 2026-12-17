import AppKit
import CoreText
@testable import TAIO

/// Run only inside the disposable app created by check-workers.sh. Never
/// signal a process unless its executable is inside this exact test bundle.
@main struct WorkerCheck {
    struct CheckFailed: Error { let message: String }
    static func check(_ result: Bool, _ message: String) throws {
        if !result { throw CheckFailed(message: message) }
    }

    static func owned(_ pid: pid_t, _ role: WorkerRole) -> Bool {
        guard pid > 1, pid != getpid(), Bundle.main.bundleIdentifier == "com.darkside.TAIO.WorkerCheck" else { return false }
        var path = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &path, UInt32(path.count)) > 0 &&
            String(cString: path) == role.bundle.appending(path: "Contents/MacOS/\(role.rawValue)").path
    }

    @MainActor static func run() async throws {
        let supervisor = WorkerSupervisor.shared
        defer { supervisor.shutdown() }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(repeating: 9, count: 8192).write(to: folder.appending(path: "sample.log"))
        let appPID: pid_t = try await WorkerRequest.ping(.applications).call()
        try check(owned(appPID, .applications), "Wrong applications service")
        try check(WorkerSample(pid: appPID, role: .applications) != nil, "No process metrics")
        supervisor.stop(.applications)
        do {
            let _: pid_t = try await WorkerRequest.ping(.applications).call()
            throw CheckFailed(message: "Stopped service restarted on next query")
        } catch let error as WorkerFailure {
            try check(error.message == WorkerFailure.stopped.message, "Wrong stopped state")
        }
        let restart = Task { await supervisor.restart(.applications) }
        let menu: AXWorker.Reply<[MenuBarAccessibilityReader.Item]> = try await WorkerRequest.menuItems([]).call()
        let windows: AXWorker.Reply<[ManagedWindow]> = try await WorkerRequest.dock(getpid(), getpid()).call()
        print("Accessibility in isolated test only", menu.authorized, windows.authorized)
        let audio: AudioInventory = try await WorkerRequest.audio(true, getpid()).call()
        let rebound = audio.resolvedForHost(mixer: true)
        let local = AudioInventory.read(mixer: true, host: getpid())
        try check(Set(audio.devices.map(\.uid)) == Set(local.devices.map(\.uid)), "Audio device mismatch")
        try check(audio.processes.allSatisfy { $0.pid != getpid() }, "Host audio included")
        let workerPIDs = Set(audio.processes.map(\.pid))
        let matched = Set(rebound.processes.map(\.pid))
        try check(matched.isSubset(of: workerPIDs) && !matched.contains(getpid()), "Unexpected audio target")
        for source in local.processes where workerPIDs.contains(source.pid) {
            try check(rebound.processes.contains { $0.sameSource(as: source) },
                      "Worker audio metadata did not match the host process object")
        }
        print("Audio enumeration only", audio.devices.count, "devices", matched.count, "matched processes")
        let context = CGContext(data: nil, width: 640, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 160))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.textPosition = CGPoint(x: 20, y: 50)
        let text = NSAttributedString(string: "Worker 12345", attributes: [.font: NSFont.systemFont(ofSize: 72)])
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        let png = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
        let result: String = try await WorkerRequest.recognize.call(attachment: png)
        try check(result.contains("12345"), "OCR result missing")
        print("OCR sample recognized")
        let request = JunkScanRequest(locations: JunkLocations(), folder: folder, cutoff: .distantFuture,
                                      minimum: 0, kinds: [.log])
        let junk = try await FileWorkers.junk(request) { _ in }
        let (tree, skipped) = try await FileWorkers.disk(folder, bookmarks: [])
        try check(skipped == 0 && tree.children.count == 1, "Disk snapshot lost a file")
        try check(junk.report.matches == 1 && junk.report.unreadable == 0, "Junk scan failed")
        let diskPID: pid_t = try await WorkerRequest.ping(.disk).call(limit: .seconds(4))
        let junkPID: pid_t = try await WorkerRequest.ping(.junk).call(limit: .seconds(4))
        try check(owned(diskPID, .disk) && owned(junkPID, .junk) && diskPID != junkPID, "Wrong peers")
        print("Independent scan services", diskPID, junkPID)
        try check(kill(diskPID, SIGSTOP) == 0, "Could not suspend test service")
        defer { if owned(diskPID, .disk) { kill(diskPID, SIGCONT) } }
        do {
            let _: pid_t = try await WorkerRequest.ping(.disk).call(limit: .milliseconds(300))
            throw CheckFailed(message: "Unresponsive service returned a result")
        } catch let error as WorkerFailure {
            try check(error.message == WorkerFailure.timeout.message, "Missed timeout")
        }
        let peer: pid_t = try await WorkerRequest.ping(.junk).call(limit: .seconds(2))
        try check(peer == junkPID, "Timeout affected the other service")
        try check(!owned(diskPID, .disk), "Timed out service still present")
        print("Timeout contained")
        try check(owned(junkPID, .junk) && kill(junkPID, SIGKILL) == 0, "Cannot terminate private test worker")
        try await Task.sleep(for: .milliseconds(400))
        let page = try junk.page(.init())
        try check(page.items.first?.isCurrent() == true, "Detached index unavailable after crash")
        let t = ContinuousClock.now
        let restarted: pid_t = try await WorkerRequest.ping(.junk).call(limit: .seconds(18))
        try check(restarted != junkPID && owned(restarted, .junk), "No recovery")
        print("Crash contained, snapshot retained, restarted", restarted, t.duration(to: .now))
        await restart.value
        let newAppPID: pid_t = try await WorkerRequest.ping(.applications).call()
        try check(owned(newAppPID, .applications) && newAppPID != appPID, "Manual restart failed")
        let running = Task { () throws -> pid_t in try await WorkerRequest.ping(.applications).call() }
        running.cancel()
        _ = try? await running.value
        let repeated: pid_t = try await WorkerRequest.ping(.applications).call()
        try check(repeated == newAppPID, "Cancellation invalidated a shared channel")
        print("Stop, restart and metrics passed")
    }

    @MainActor static func main() async {
        do { try await run() }
        catch { print("Worker check failed", error); exit(1) }
    }
}
