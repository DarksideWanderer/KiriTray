import Foundation
import Darwin
import TAIOPowerSupport

// No socket, shell execution, arbitrary command, or arbitrary root output path.
let jobID = "com.darkside.TAIO.PowerLease"
let helperPath = "/Library/PrivilegedHelperTools/\(jobID)"
let plistPath = "/Library/LaunchDaemons/\(jobID).plist"
let journalPath = "/var/db/\(jobID).recovery"
let lockPath = "/var/run/\(jobID).lock"

func run(_ executable: String, _ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw PowerLeaseError.message("\(PowerIssue.command.rawValue) (\(URL(fileURLWithPath: executable).lastPathComponent), \(process.terminationStatus))")
    }
    return String(decoding: data, as: UTF8.self)
}

struct PMSetBackend: PowerSleepBackend {
    func sleepDisabled() throws -> Bool {
        try PowerLeaseSession.parseSleepDisabled(run("/usr/bin/pmset", ["-g"]))
    }
    func setSleepDisabled(_ disabled: Bool) throws {
        _ = try run("/usr/bin/pmset", ["-a", "disablesleep", disabled ? "1" : "0"])
    }
}

func rootFile(_ path: String, flags: Int32) throws -> Int32 {
    let fd = open(path, flags | O_NOFOLLOW | O_CLOEXEC, 0o600)
    var info = stat()
    guard fd >= 0 else { throw PowerLeaseError.message(PowerIssue.journalOpen.rawValue) }
    guard fstat(fd, &info) == 0, info.st_uid == 0,
          info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
          info.st_mode & 0o022 == 0 else {
        close(fd)
        throw PowerLeaseError.message(PowerIssue.journalPermissions.rawValue)
    }
    return fd
}

func recordRecovery() throws {
    let fd = try rootFile(journalPath, flags: O_WRONLY | O_CREAT | O_EXCL)
    defer { close(fd) }
    let bytes = Array("TAIO restore SleepDisabled=0\n".utf8)
    guard bytes.withUnsafeBytes({ write(fd, $0.baseAddress, $0.count) }) == bytes.count,
          fsync(fd) == 0 else { throw PowerLeaseError.message(PowerIssue.journalSave.rawValue) }
}

func restore() throws {
    try PowerLeaseSession().restore(backend: PMSetBackend()) {
        guard unlink(journalPath) == 0 else { throw PowerLeaseError.message(PowerIssue.journalCleanup.rawValue) }
    }
}

func recoveryExists() throws -> Bool {
    if access(journalPath, F_OK) != 0 {
        guard errno == ENOENT else { throw PowerLeaseError.message(PowerIssue.journalRead.rawValue) }
        return false
    }
    let fd = try rootFile(journalPath, flags: O_RDONLY)
    close(fd)
    return true
}

func main() throws {
    guard geteuid() == 0 else { throw PowerLeaseError.message(PowerIssue.admin.rawValue) }
    let args = Array(CommandLine.arguments.dropFirst())
    guard args.count == 4, ["--install", "--run"].contains(args[0]),
          let uid = uid_t(args[1]), uid != 0, let pid = pid_t(args[2]), pid > 1,
          args[3].hasPrefix("/"), !args[3].contains("\n") else {
        throw PowerLeaseError.message(PowerIssue.invalid.rawValue)
    }
    let lock = try rootFile(lockPath, flags: O_RDWR | O_CREAT)
    defer { close(lock) }
    guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
        throw PowerLeaseError.message(PowerIssue.duplicate.rawValue)
    }

    // A crash/reboot path always restores even when its old lease is missing.
    if try recoveryExists() {
        try restore()
        if args[0] == "--run" {
            (try? PowerLeaseFile(path: args[3], owner: uid))?.writeStatus("error: \(PowerIssue.interrupted.rawValue)")
            return
        }
    }
    let lease: PowerLeaseFile
    do { lease = try PowerLeaseFile(path: args[3], owner: uid) }
    catch { if args[0] == "--run" { return }; throw error }
    guard lease.isFresh(), kill(pid, 0) == 0 else {
        if args[0] == "--run" { return }
        throw PowerLeaseError.message(PowerIssue.ended.rawValue)
    }

    if args[0] == "--install" {
        let plist: [String: Any] = [
            "Label": jobID,
            "ProgramArguments": [helperPath, "--run", args[1], args[2], args[3]],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "ThrottleInterval": 5,
            "ProcessType": "Background"
        ]
        // Validate an existing destination before replacing it; never follow a link.
        if access(plistPath, F_OK) == 0 { let fd = try rootFile(plistPath, flags: O_RDONLY); close(fd) }
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: URL(fileURLWithPath: plistPath), options: .atomic)
        guard chmod(plistPath, 0o644) == 0, chown(plistPath, 0, 0) == 0 else {
            throw PowerLeaseError.message(PowerIssue.permissions.rawValue)
        }
        _ = try? run("/bin/launchctl", ["bootout", "system/\(jobID)"])
        // Release before launchd starts the single root worker.
        _ = flock(lock, LOCK_UN)
        _ = try run("/bin/launchctl", ["bootstrap", "system", plistPath])
        return
    }

    guard lease.readStatus() == "pending" else {
        lease.writeStatus("error: \(PowerIssue.expired.rawValue)")
        return
    }

    do {
        try PowerLeaseSession().begin(backend: PMSetBackend(), recordRecovery: recordRecovery)
        lease.writeStatus("active")
        while lease.isFresh(), kill(pid, 0) == 0 { Thread.sleep(forTimeInterval: 1) }
        lease.writeStatus("stopping")
        try restore()
        lease.writeStatus("stopped")
    } catch {
        if try recoveryExists() {
            do { try restore() }
            catch {
                lease.writeStatus("error: \(PowerIssue.recover.rawValue) (\(error.localizedDescription))")
                throw error
            }
        }
        lease.writeStatus("error: \(error.localizedDescription)")
        // A handled start failure needs no launchd retry; failed restore throws.
    }
}

do { try main() }
catch {
    fputs("\(error.localizedDescription)\n", stderr)
    exit(1)
}
