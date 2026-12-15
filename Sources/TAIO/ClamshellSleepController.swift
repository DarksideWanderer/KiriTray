import AppKit
import TAIOPowerSupport

/// App-wide lifetime: dismissing the menu or main window does not end a session.
@MainActor
final class ClamshellSleepController: ObservableObject {
    static let shared = ClamshellSleepController()
    @Published private(set) var isEnabled = false
    @Published private(set) var isBusy = false
    @Published private(set) var status = "已关闭"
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
        alert.messageText = "开启合盖不休眠？"
        alert.informativeText = "接电和电池供电均生效，会增加耗电。此功能会暂时禁止系统休眠（也包括手动休眠），不阻止关机。开启需要管理员授权并安装休眠恢复辅助组件；关闭开关、退出 TAIO 或心跳中断后会恢复。合盖运行时请保持通风。"
        alert.addButton(withTitle: "开启并授权")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        start()
    }

    private func start() {
        do {
            guard let helper = Bundle.main.url(forAuxiliaryExecutable: "TAIOPowerHelper") else {
                throw PowerLeaseError.message("当前应用包缺少电源辅助组件，请重新打包")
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
            isBusy = true; stopping = false; status = "等待管理员授权"; errorMessage = nil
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
                        self.fail(message.isEmpty ? "管理员授权未完成，未开启合盖不休眠" : message)
                    } else if !self.isEnabled { self.status = "正在开启合盖不休眠" }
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
            cleanup(); isEnabled = false; isBusy = false; status = "已关闭，正常休眠已恢复"
            return
        }
        if stopping {
            if let deadline, Date() > deadline {
                errorMessage = "辅助组件尚未确认恢复休眠；正在继续等待恢复，请勿把电脑放入包内。"
                self.deadline = nil
            }
            return
        }
        if result == "active" {
            isEnabled = true; isBusy = false; status = "已开启 · 电池和接电均生效"
            deadline = nil
        } else if let deadline, Date() > deadline {
            fail("开启超时，已结束会话；辅助组件会恢复正常休眠")
            return
        }
    }

    func stop() {
        guard lease != nil else { return }
        stopping = true; isBusy = true; status = "正在恢复正常休眠"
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
        status = "未开启或会话已中断"; errorMessage = message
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
