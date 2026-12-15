import Foundation
import Testing
@testable import TAIO

private final class WorkerGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var started = false
    private var released = false
    private var finished = false

    func wait(cooperatively: Bool = false) throws {
        condition.lock()
        defer { finished = true; condition.unlock() }
        started = true
        let deadline = Date().addingTimeInterval(3)
        while !released, Date() < deadline {
            if cooperatively { try Task.checkCancellation() }
            _ = condition.wait(until: Date().addingTimeInterval(0.01))
        }
    }
    func release() { condition.lock(); released = true; condition.broadcast(); condition.unlock() }
    var hasStarted: Bool { condition.lock(); defer { condition.unlock() }; return started }
    var hasFinished: Bool { condition.lock(); defer { condition.unlock() }; return finished }
}

@MainActor
private func eventually(_ condition: () -> Bool) async throws {
    for _ in 0..<200 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(condition(), "Timed out waiting for asynchronous work")
}

// Each case deliberately blocks one or two workers to test overlapping operations.
// Running all gates together can exhaust the cooperative thread pool until timeout.
@Suite(.serialized)
struct ConcurrencyRegressionTests {
    @Test @MainActor func clearingScanReleasesTreeAndInvalidatesPendingWork() async throws {
        let gate = WorkerGate()
        defer { gate.release() }
        let scanner = DiskScanner { url in
            if url.lastPathComponent == "slow" { try gate.wait() }
            return (DiskNode(url: url, logicalSize: 5, allocatedSize: 5, modifiedAt: nil, isDirectory: true, children: []), 3)
        }
        scanner.scan(URL(fileURLWithPath: "/first"))
        try await eventually { !scanner.isScanning }
        weak var tree = scanner.root
        #expect(tree != nil)
        scanner.scan(URL(fileURLWithPath: "/slow"))
        try await eventually { gate.hasStarted }
        #expect(scanner.inaccessibleCount == 3)
        scanner.clearResult()
        try await eventually { tree == nil }
        gate.release()
        try await eventually { gate.hasFinished }
        #expect(scanner.root == nil)
        #expect(scanner.selectedNode == nil)
        #expect(scanner.inaccessibleCount == 0)
        #expect(!scanner.isScanning)
    }

    @Test @MainActor func cancellationReachesWorker() async throws {
        let gate = WorkerGate()
        defer { gate.release() }
        let task = Task { try await BackgroundWork.run { try gate.wait(cooperatively: true) } }
        try await eventually { gate.hasStarted }
        task.cancel()
        do { try await task.value; Issue.record("Cancelled work returned success") }
        catch { #expect(error is CancellationError) }
        #expect(gate.hasFinished)
    }

    @Test @MainActor func supersededDiskScanCannotFinishReplacementOrPublishOldRoot() async throws {
        let first = WorkerGate(), second = WorkerGate()
        defer { first.release(); second.release() }
        let scanner = DiskScanner { url in
            try (url.lastPathComponent == "first" ? first : second).wait()
            return (DiskNode(url: url, logicalSize: 1, allocatedSize: 1, modifiedAt: nil, isDirectory: true, children: []), 0)
        }
        scanner.scan(URL(fileURLWithPath: "/first"))
        try await eventually { first.hasStarted }
        scanner.scan(URL(fileURLWithPath: "/second"))
        try await eventually { second.hasStarted }
        first.release()
        try await eventually { first.hasFinished }
        try await Task.sleep(for: .milliseconds(30))
        #expect(scanner.isScanning)
        #expect(scanner.root == nil)
        second.release()
        try await eventually { !scanner.isScanning }
        #expect(scanner.root?.url.lastPathComponent == "second")
    }

    @Test @MainActor func stoppingDiskScanKeepsLastCompletedResult() async throws {
        let gate = WorkerGate()
        defer { gate.release() }
        let scanner = DiskScanner { url in
            if url.lastPathComponent == "slow" { try gate.wait() }
            return (DiskNode(url: url, logicalSize: 1, allocatedSize: 1, modifiedAt: nil, isDirectory: true, children: []), 0)
        }
        scanner.scan(URL(fileURLWithPath: "/completed"))
        try await eventually { !scanner.isScanning }
        scanner.scan(URL(fileURLWithPath: "/slow"))
        try await eventually { gate.hasStarted }
        scanner.cancel()
        gate.release()
        try await eventually { gate.hasFinished }
        try await Task.sleep(for: .milliseconds(30))
        #expect(!scanner.isScanning)
        #expect(scanner.root?.url.lastPathComponent == "completed")
    }

    @Test @MainActor func applicationAnalysisIsBoundToCurrentSelection() async throws {
        let first = WorkerGate(), second = WorkerGate()
        defer { first.release(); second.release() }
        let a = application("first"), b = application("second")
        let store = ApplicationsStore(discover: { [a, b] }, findRelated: { app in
            try (app.id == a.id ? first : second).wait()
            return [RelatedFile(url: app.url, category: .application, size: 1, confidence: 100)]
        })
        store.analyze(a)
        try await eventually { first.hasStarted }
        store.analyze(b)
        try await eventually { second.hasStarted }
        first.release()
        try await eventually { first.hasFinished }
        try await Task.sleep(for: .milliseconds(30))
        #expect(store.isAnalyzing)
        #expect(store.relatedFiles.isEmpty)
        #expect(store.analyzedApplicationID == b.id)
        var refused = false
        store.uninstall(a) { refused = $0 != nil }
        #expect(refused)
        second.release()
        try await eventually { !store.isAnalyzing }
        #expect(store.relatedFiles.map(\.url) == [b.url])
    }

    @Test @MainActor func independentModulesProgressWhileScanWorkerIsBusy() async throws {
        let gate = WorkerGate()
        defer { gate.release() }
        let scanner = DiskScanner { url in
            try gate.wait()
            return (DiskNode(url: url, logicalSize: 0, allocatedSize: 0, modifiedAt: nil, isDirectory: true, children: []), 0)
        }
        scanner.scan(URL(fileURLWithPath: "/busy"))
        try await eventually { gate.hasStarted }
        let app = application("parallel")
        let store = ApplicationsStore(discover: { [app] }, findRelated: { _ in [] })
        try await eventually { !store.isRefreshing }
        #expect(store.applications == [app])
        #expect(scanner.isScanning)
        scanner.cancel()
    }

    private func application(_ id: String) -> InstalledApplication {
        InstalledApplication(id: id, name: id, url: URL(fileURLWithPath: "/tmp/\(id).app"), version: "1", bundleIdentifier: "test.\(id)")
    }
}

struct FinderContextReaderTests {
    @Test func preservesUnicodeNewlinesAndTrailingSpacesInFilenames() throws {
        let value = try FinderContextReader.parse(Data("/tmp/目录\0/tmp/目录/line\nbreak \n".utf8))
        #expect(value.directory == "/tmp/目录")
        #expect(value.selected == ["/tmp/目录/line\nbreak "])
    }
    @Test func rejectsNonAbsoluteAndOversizedSelections() {
        #expect(throws: (any Error).self) { try FinderContextReader.parse(Data("relative\n".utf8)) }
        let oversized = (["/tmp"] + Array(repeating: "/tmp/file", count: 129)).joined(separator: "\0") + "\n"
        #expect(throws: (any Error).self) { try FinderContextReader.parse(Data(oversized.utf8)) }
    }
}

struct CaptureWorkflowTests {
    @Test func recordingAndScreenshotHaveSeparateActions() {
        #expect(CaptureSelectionPolicy.actions(for: .recording) == [.recording])
        #expect(CaptureSelectionPolicy.actions(for: .copy) == [.copy, .save, .longScreenshot])
    }
}

struct ProcessOutputDrainTests {
    @Test func drainsMoreThanPipeCapacityAndBoundsDiagnostics() async throws {
        let count = try await BackgroundWork.run {
            let output = ProcessOutputDrain(limit: 4_096)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/dd")
            process.arguments = ["if=/dev/zero", "bs=65536", "count=32"]
            process.standardOutput = output.pipe
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { output.launchFailed(); throw error }
            // A broken drain must not leave the test process running forever.
            let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: deadline)
            process.waitUntilExit()
            deadline.cancel()
            #expect(process.terminationStatus == 0)
            return output.finish().utf8.count
        }
        #expect(count == 4_096)
    }
}
