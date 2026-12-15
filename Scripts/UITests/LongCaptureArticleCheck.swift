import AppKit
import ScreenCaptureKit

// Standalone test driver. Link the production session, mask, geometry and stitcher.
enum CaptureError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case let .message(value) = self { return value }; return nil }
}

@main @MainActor enum ArticleCheck {
    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task {
            do {
                let mode = CommandLine.arguments.contains("--variable") ? "variable" : "native"
                try await run(mode: mode)
                exit(0)
            } catch {
                print("FAIL",error.localizedDescription)
                exit(1)
            }
        }
        NSApp.run()
    }

    static func wait(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }

    static func run(mode: String) async throws {
        guard CGPreflightScreenCaptureAccess(), CGPreflightPostEventAccess(),
              (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool != true,
              ["com.darkside.TAIO", "cn.better365.iShotPro", "cn.better365.iShotProHelper"].allSatisfy({
                  NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
              }) else { throw CaptureError.message("Check isolation and permissions") }
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appending(path: ".build/interaction")
        let page = directory.appending(path: "article.html")
        guard FileManager.default.fileExists(atPath: page.path) else {throw CaptureError.message("Render the article first")}
        let child = Process()
        let profile = directory.appending(path: "chrome-\(UUID())")
        child.executableURL = URL(fileURLWithPath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
        child.arguments = ["--user-data-dir=\(profile.path)", "--no-first-run", "--disable-background-networking",
                           "--disable-extensions", "--disable-sync", "--no-default-browser-check", "--disable-default-apps",
                           "--window-size=960,740", "--window-position=180,110", "--app=\(page.absoluteString)?\(mode)"]
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        defer { if child.isRunning {child.terminate()} }

        func articleWindow() async throws -> SCWindow? {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            return content.windows.first {
                $0.owningApplication?.processID == child.processIdentifier && $0.title?.hasPrefix("TAIO-MATH_") == true
            }
        }
        for _ in 0..<40 {
            try await wait(250)
            if try await articleWindow() != nil {break}
        }
        try await wait(650)
        guard let window = try await articleWindow(), let name = window.title else {throw CaptureError.message("No isolated test tab")}
        let fields = name.split(separator: "_")
        guard fields.count >= 6, let w = Int(fields[1]), let h = Int(fields[2]), let bodyHeight = Int(fields[3]),
              fields[4] == "0", w >= 766, h >= 488 else {throw CaptureError.message("Unexpected page geometry: \(name)")}
        let region = CGRect(x: window.frame.midX.rounded() - 383, y: window.frame.maxY - CGFloat(h/2) - 244,
                            width: 766, height: 488)
        let center = CGPoint(x: region.midX, y: region.midY)
        print(mode, name, window.frame, region)
        guard window.frame.contains(region), let source = LongCaptureSource.at(center), source.pid == child.processIdentifier,
              source.windowID == window.windowID else {throw CaptureError.message("Test page covered")}
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.sourceRect = region.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY)
        config.width = 766
        config.height = 488
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        var samples = 0, finished = false
        var lastSample: CGImage?, exported: URL?
        let suite = "TAIO.Article.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let location = ScreenshotSaveLocation(defaults: defaults)
        try location.setDirectory(directory)
        let session = LongCaptureSession(target: CaptureTarget(rect: region, windowID: nil), saveLocation: location, captureFrame: {
            guard child.isRunning, LongCaptureSource.at(center) == source else {throw CaptureError.message("Target changed")}
            samples += 1
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            lastSample = image
            return image
        }, completion: { _, url in finished = true; exported = url })
        session.start()
        defer { if !finished {session.cancel()} }
        try await wait(950)
        guard session.ready, samples == 1, LongCaptureSource.at(center) == source else {
            throw CaptureError.message(session.warning ?? "Initial viewport missing")
        }
        session.toggleAutomatic()
        var progress = ""
        for i in 0..<550 where session.automatic {
            try await wait(125)
            if i % 25 == 0, progress != session.dimensions {
                progress = session.dimensions
                print(progress)
                fflush(stdout)
            }
        }
        let end = try await articleWindow()?.title ?? ""
        let expected = bodyHeight + 70
        print("expected", expected, "result", session.dimensions, session.warning ?? session.status, samples, "samples", end)
        if let lastSample {
            try NSBitmapImageRep(cgImage: lastSample).representation(using: .png, properties: [:])?
                .write(to: directory.appending(path: "\(mode)-end.png"))
        }
        let before = samples
        try await wait(450)
        guard !session.automatic, samples == before else {throw CaptureError.message("Still sampling")}
        session.handle(.save)
        for _ in 0..<50 where !finished { try await wait(100) }
        guard let exported else { throw CaptureError.message("Export failed") }
        let result = directory.appending(path: "\(mode).png")
        try Data(contentsOf: exported).write(to: result, options: .atomic)
        guard session.dimensions.hasPrefix("766 × \(expected) "), end.contains("_\(bodyHeight-418)_"),
              session.warning == nil else {throw CaptureError.message("Unexpected displacement")}
        print("PASS",mode, result.lastPathComponent)
    }
}
