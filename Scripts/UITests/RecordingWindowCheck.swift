import AppKit
import AVFoundation
@testable import TAIO

/// Only the generated test window is eligible. Audio, mic, cursor and
/// global shortcuts stay disabled. All movie files are temporary.
@main @MainActor enum RecordingWindowCheck {
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task {
            do { try await check(); exit(0) }
            catch { print(error.localizedDescription); exit(1) }
        }
        NSApp.run()
    }

    static func check() async throws {
        guard CGPreflightScreenCaptureAccess() else { throw CaptureError.message("No capture permission") }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let window = NSWindow(contentRect: CGRect(x: 40, y: 50, width: 960, height: 540),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .systemTeal
        window.title = "TAIO recording fixture"
        window.orderBack(nil)
        defer { window.orderOut(nil); window.close() }
        let number = window.windowNumber
        guard number > 0 else { throw CaptureError.message("Missing fixture") }
        let target = CaptureTarget(rect: window.frame, windowID: CGWindowID(number))
        let capture = CaptureCoordinator(registerHotkeys: false, recordingFolder: folder)
        capture.systemAudio = false
        capture.microphone = false
        capture.recordingShowsCursor = false
        capture.recordingResolution = .hd
        capture.recordingDelay = 1
        capture.recordingDuration = 3
        capture.frameRate = 30
        capture.recordSelection(target)
        try await Task.sleep(for: .milliseconds(400))
        guard capture.busy, !capture.recording else { throw CaptureError.message("Unexpected early recording") }
        capture.cancelPendingCapture()
        try await Task.sleep(for: .milliseconds(250))
        guard !capture.busy, !capture.recording,
              try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty else {
            throw CaptureError.message("Countdown cancellation failed")
        }
        capture.recordSelection(target)
        let deadline = ContinuousClock.now.advanced(by: .seconds(25))
        var frames = 0
        while capture.lastRecording == nil, capture.errorMessage == nil, ContinuousClock.now < deadline {
            if capture.recording {
                frames += 1
                window.backgroundColor = frames.isMultiple(of: 2) ? .systemBlue : .systemTeal
            }
            try await Task.sleep(for: .milliseconds(80))
        }
        guard let output = capture.lastRecording, !capture.recording, !capture.busy,
              capture.recordingDeadline == nil, frames > 10 else {
            capture.stop()
            throw CaptureError.message(capture.errorMessage ?? "Missing movie or auto-stop")
        }
        let asset = AVURLAsset(url: output)
        let seconds = try await asset.load(.duration).seconds
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw CaptureError.message("No video") }
        let size = try await video.load(.naturalSize)
        let sound = try await asset.loadTracks(withMediaType: .audio)
        print("Cancelled first countdown. Video \(size.width) × \(size.height), \(seconds) seconds, audio tracks \(sound.count).")
        guard size.width <= 1280, size.height <= 720, size.width > 0, size.height > 0, sound.isEmpty,
              (2.35...4.2).contains(seconds) else { throw CaptureError.message("Unexpected recording properties") }
    }
}
