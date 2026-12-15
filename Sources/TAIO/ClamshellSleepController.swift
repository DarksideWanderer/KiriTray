import AppKit
import TAIOPowerSupport

/// App-wide lifetime: dismissing the menu or main window does not end a session.
@MainActor
final class ClamshellSleepController: ObservableObject {
    static let shared = ClamshellSleepController()
    @Published private(set) var isEnabled = false
    @Published private(set) var isBusy = false
    @Published private(set) var status = L10n.tr("off")
    @Published var errorMessage: String?
    private var lease: PowerLeaseFile?
    private var leaseURL: URL?
    private var timer: Timer?
    private var heartbeatTimer: DispatchSourceTimer?
    private var authorization: Process?
    private var deadline: Date?
    private var stopping = false

    func toggle() {
        if isEnabled { stop(); return }
        guard !isBusy else { return }
        let alert = NSAlert()
        alert.messageText = L10n.tr("keep.awake.with.lid.closed")
        alert.informativeText = L10n.tr("uses.more.power.on.battery.and.ac.prevents")
        alert.addButton(withTitle: L10n.tr("enable.and.authorize"))
        alert.addButton(withTitle: L10n.tr("cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        start()
    }

    private func start() {
        do {
            guard let helper = Bundle.main.url(forAuxiliaryExecutable: "TAIOPowerHelper") else {
                throw PowerLeaseError.message(L10n.tr("power.helper.missing.rebuild.the.app"))
            }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("taio-power-\(UUID().uuidString).lease")
            let file = try PowerLeaseFile(path: url.path, owner: getuid(), create: true)
            lease = file; leaseURL = url
            file.writeStatus("pending")
            file.heartbeat()
            // A modal alert, menu tracking or busy UI must not expire the lease.
            let heartbeat = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "com.darkside.TAIO.power-heartbeat", qos: .utility))
            heartbeat.schedule(deadline: .now() + 2, repeating: 2)
            heartbeat.setEventHandler { file.heartbeat() }
            heartbeat.resume()
            heartbeatTimer = heartbeat
            isBusy = true; stopping = false; status = L10n.tr("waiting.for.administrator.approval"); errorMessage = nil
            deadline = Date().addingTimeInterval(180)
            let installed = "/Library/PrivilegedHelperTools/com.darkside.TAIO.PowerLease"
            let commands = [
                "/usr/bin/install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools",
                "/usr/bin/install -o root -g wheel -m 755 \(Self.shellQuote(helper.path)) \(Self.shellQuote(installed))",
                "\(Self.shellQuote(installed)) --install \(getuid()) \(ProcessInfo.processInfo.processIdentifier) \(Self.shellQuote(url.path))"
            ].joined(separator: " && ")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", "do shell script \(Self.appleScriptString(commands)) with administrator privileges"]
            let pipe = Pipe()
            process.standardError = pipe
            process.standardOutput = FileHandle.nullDevice
            process.terminationHandler = { [weak self] process in
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                Task { @MainActor in
                    guard let self, self.authorization === process else { return }
                    self.authorization = nil
                    if process.terminationStatus != 0 {
                        let message = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                        self.fail(message.isEmpty ? L10n.tr("not.enabled.administrator.approval.incomplete") : message)
                    } else if !self.isEnabled { self.status = L10n.tr("enabling.closed.lid.mode") }
                }
            }
            authorization = process
            try process.run()
            timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.poll() }
            }
        } catch { fail(error.localizedDescription) }
    }

    private func poll() {
        guard let lease else { return }
        let result = lease.readStatus()
        if result.hasPrefix("error:") { fail(String(result.dropFirst(6))); return }
        if result == "stopped" {
            cleanup(); isEnabled = false; isBusy = false; status = L10n.tr("off.sleep.restored")
            return
        }
        if stopping {
            if let deadline, Date() > deadline {
                errorMessage = L10n.tr("sleep.restoration.unconfirmed.keep.the.computer.out.of")
                self.deadline = nil
            }
            return
        }
        if result == "active" {
            isEnabled = true; isBusy = false; status = L10n.tr("on.battery.and.ac")
            deadline = nil
        } else if let deadline, Date() > deadline {
            fail(L10n.tr("timed.out.session.ended.the.helper.will.restore"))
            return
        }
    }

    func stop() {
        guard lease != nil else { return }
        stopping = true; isBusy = true; status = L10n.tr("restoring.sleep")
        heartbeatTimer?.cancel(); heartbeatTimer = nil
        deadline = Date().addingTimeInterval(20)
        if let leaseURL { try? FileManager.default.removeItem(at: leaseURL) }
        // Keep the descriptor to receive the helper's final acknowledgement.
    }

    func applicationWillTerminate() {
        if let leaseURL { try? FileManager.default.removeItem(at: leaseURL) }
        heartbeatTimer?.cancel(); heartbeatTimer = nil
        timer?.invalidate()
    }

    private func fail(_ message: String) {
        cleanup(); isEnabled = false; isBusy = false
        status = L10n.tr("inactive.or.interrupted"); errorMessage = Self.localizedError(message)
    }
    nonisolated static func localizedError(_ message: String) -> String {
        var result = message.trimmingCharacters(in: .whitespacesAndNewlines)
        for issue in PowerIssue.allCases where result.contains(issue.rawValue) {
            result = result.replacingOccurrences(of: issue.rawValue, with: L10n.tr(issue.rawValue))
        }
        return result
    }

    private func cleanup() {
        if let leaseURL { try? FileManager.default.removeItem(at: leaseURL) }
        heartbeatTimer?.cancel(); heartbeatTimer = nil
        let authorization = self.authorization; self.authorization = nil
        if authorization?.isRunning == true { authorization?.terminate() }
        timer?.invalidate(); timer = nil; lease = nil; leaseURL = nil; deadline = nil
    }
    static func shellQuote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    static func appleScriptString(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
