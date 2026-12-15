import AppKit
import Foundation
import Darwin
import ServiceManagement

struct ManagedApplication: Identifiable, Hashable {
    let id: String
    let processIdentifier: pid_t
    let name: String
    let bundleIdentifier: String
    let bundleURL: URL?
    let memoryBytes: UInt64
    let visibleWindowCount: Int
    let isActive: Bool
    let backgroundSince: Date?
}

struct AppOffRule: Codable, Equatable {
    var isEnabled = false
    var closeWithoutWindows = false
    var backgroundMinutes = 30
    var memoryLimitMB = 0

    func triggerReason(for application: ManagedApplication, now: Date) -> String? {
        guard isEnabled else { return nil }
        if closeWithoutWindows, application.visibleWindowCount == 0 { return L10n.tr("no.visible.windows") }
        if backgroundMinutes > 0,
           let since = application.backgroundSince,
           now.timeIntervalSince(since) >= Double(backgroundMinutes * 60) {
            return L10n.tr("background.over.min", "\(backgroundMinutes)")
        }
        if memoryLimitMB > 0,
           application.memoryBytes >= UInt64(memoryLimitMB) * 1_000_000 {
            return L10n.tr("memory.over.mb", "\(memoryLimitMB)")
        }
        return nil
    }
}

struct AppOffHistoryItem: Identifiable, Codable {
    let id: UUID
    let date: Date
    let applicationName: String
    let reason: String
}

struct AppOffMemorySample: Identifiable, Codable {
    let id: UUID
    let date: Date
    let bytes: UInt64
}

@MainActor
final class AppOffStore: ObservableObject {
    @Published private(set) var applications: [ManagedApplication] = []
    @Published private(set) var history: [AppOffHistoryItem] = []
    @Published private(set) var memoryHistory: [AppOffMemorySample] = []
    @Published private(set) var ignoredBundleIdentifiers: Set<String> = []
    @Published private(set) var automationEnabled: Bool
    @Published var totalMemoryLimitMB: Int
    @Published var errorMessage: String?
    @Published private(set) var rules: [String: AppOffRule] = [:]

    private var timer: Timer?
    private var viewVisible = false
    var isSampling: Bool { timer?.isValid == true }
    private var backgroundDates: [String: Date] = [:]
    private let rulesKey = "TAIO.AppOff.rules"
    private let historyKey = "TAIO.AppOff.history"
    private let ignoredKey = "TAIO.AppOff.ignored"
    private static let automationKey = "TAIO.AppOff.automationEnabled"
    private let defaults: UserDefaults
    private let totalMemoryLimitKey = "TAIO.AppOff.totalMemoryLimitMB"

    static func automationRequested(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: automationKey)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        automationEnabled = Self.automationRequested(in: defaults)
        totalMemoryLimitMB = defaults.integer(forKey: totalMemoryLimitKey)
        if let data = defaults.data(forKey: rulesKey),
           let saved = try? JSONDecoder().decode([String: AppOffRule].self, from: data) { rules = saved }
        if let data = defaults.data(forKey: historyKey),
           let saved = try? JSONDecoder().decode([AppOffHistoryItem].self, from: data) { history = saved }
        if let saved = defaults.stringArray(forKey: ignoredKey) { ignoredBundleIdentifiers = Set(saved) }
        updateSampling()
    }

    deinit { timer?.invalidate() }

    func setViewVisible(_ visible: Bool) {
        viewVisible = visible
        updateSampling()
    }

    private func updateSampling() {
        guard viewVisible || automationEnabled else {
            timer?.invalidate()
            timer = nil
            // Do not count unobserved time towards a later auto-quit decision.
            backgroundDates.removeAll()
            applications.removeAll()
            return
        }
        guard timer == nil else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func rule(for bundleIdentifier: String) -> AppOffRule { rules[bundleIdentifier] ?? AppOffRule() }

    func setRule(_ rule: AppOffRule, for bundleIdentifier: String) {
        rules[bundleIdentifier] = rule
        persistRules()
    }

    func isIgnored(_ bundleIdentifier: String) -> Bool {
        ignoredBundleIdentifiers.contains(bundleIdentifier)
    }

    func setIgnored(_ ignored: Bool, for bundleIdentifier: String) {
        if ignored { ignoredBundleIdentifiers.insert(bundleIdentifier) }
        else { ignoredBundleIdentifiers.remove(bundleIdentifier) }
        defaults.set(Array(ignoredBundleIdentifiers).sorted(), forKey: ignoredKey)
    }

    func setAutomationEnabled(_ enabled: Bool) {
        automationEnabled = enabled
        defaults.set(enabled, forKey: Self.automationKey)
        updateSampling()
    }

    func setTotalMemoryLimit(_ megabytes: Int) {
        totalMemoryLimitMB = max(0, megabytes)
        defaults.set(totalMemoryLimitMB, forKey: totalMemoryLimitKey)
    }

    func clearHistory() {
        history.removeAll()
        if let data = try? JSONEncoder().encode(history) { defaults.set(data, forKey: historyKey) }
    }

    private(set) var loginIssue = false
    var launchAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    func setLaunchAtLogin(_ enabled: Bool) {
        loginIssue = false
        do {
            if enabled, SMAppService.mainApp.status != .enabled {
                try SMAppService.mainApp.register()
            } else if !enabled, SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            }
            if enabled && !launchAtLogin {
                loginIssue = true
                errorMessage = L10n.tr("allow.taio.in.login.items.in.system.settings")
            }
        } catch {
            loginIssue = true
            errorMessage = error.localizedDescription
        }
    }

    func terminate(_ application: ManagedApplication, reason: String = L10n.tr("quit.manually")) {
        guard let running = NSRunningApplication(processIdentifier: application.processIdentifier), running.terminate() else { return }
        record(application.name, reason: reason)
    }

    func refresh() {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let activePID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let windowCounts = Self.windowCounts()
        let now = Date()

        applications = NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.processIdentifier != ownPID,
                  app.activationPolicy == .regular,
                  !app.isTerminated else { return nil }
            let id = app.bundleIdentifier ?? "pid:\(app.processIdentifier)"
            if app.processIdentifier == activePID { backgroundDates[id] = nil }
            else if backgroundDates[id] == nil { backgroundDates[id] = now }
            return ManagedApplication(
                id: id,
                processIdentifier: app.processIdentifier,
                name: app.localizedName ?? id,
                bundleIdentifier: id,
                bundleURL: app.bundleURL,
                memoryBytes: Self.memoryFootprint(pid: app.processIdentifier),
                visibleWindowCount: windowCounts[app.processIdentifier, default: 0],
                isActive: app.processIdentifier == activePID,
                backgroundSince: backgroundDates[id]
            )
        }
        .sorted { lhs, rhs in
            if lhs.isActive != rhs.isActive { return lhs.isActive }
            return lhs.memoryBytes > rhs.memoryBytes
        }

        let totalAppMemory = applications.reduce(UInt64(0)) { $0 + $1.memoryBytes }
        let sample = AppOffMemorySample(id: UUID(), date: now, bytes: totalAppMemory)
        if let last = memoryHistory.last, now.timeIntervalSince(last.date) < 5 {
            memoryHistory[memoryHistory.count - 1] = sample
        } else {
            memoryHistory.append(sample)
        }
        if memoryHistory.count > 720 { memoryHistory.removeFirst(memoryHistory.count - 720) }

        if automationEnabled { evaluateRules(now: now) }
    }

    private func evaluateRules(now: Date) {
        let canReadWindowList = CGPreflightScreenCaptureAccess()
        let candidates = applications
            .filter(isSafeToAutomate)
            .filter { !isIgnored($0.bundleIdentifier) }
            .sorted { $0.memoryBytes > $1.memoryBytes }

        if totalMemoryLimitMB > 0,
           candidates.reduce(UInt64(0), { $0 + $1.memoryBytes }) >= UInt64(totalMemoryLimitMB) * 1_000_000,
           let application = candidates.first {
            terminate(application, reason: L10n.tr("total.app.memory.over.mb", "\(totalMemoryLimitMB)"))
            return
        }

        for application in candidates {
            let rule = rule(for: application.bundleIdentifier)
            if let reason = rule.triggerReason(for: application, now: now) {
                if rule.closeWithoutWindows && application.visibleWindowCount == 0 && !canReadWindowList { continue }
                terminate(application, reason: reason)
            }
        }
    }

    private func isSafeToAutomate(_ application: ManagedApplication) -> Bool {
        guard !application.isActive else { return false }
        guard application.bundleIdentifier != Bundle.main.bundleIdentifier else { return false }
        guard !application.bundleIdentifier.hasPrefix("com.apple.") else { return false }
        if let path = application.bundleURL?.path,
           path.hasPrefix("/System/") || path.hasPrefix("/Library/Apple/") {
            return false
        }
        return true
    }

    private func record(_ applicationName: String, reason: String) {
        history.insert(AppOffHistoryItem(id: UUID(), date: Date(), applicationName: applicationName, reason: reason), at: 0)
        if history.count > 200 { history.removeLast(history.count - 200) }
        if let data = try? JSONEncoder().encode(history) { defaults.set(data, forKey: historyKey) }
    }

    private func persistRules() {
        if let data = try? JSONEncoder().encode(rules) { defaults.set(data, forKey: rulesKey) }
    }

    private static func memoryFootprint(pid: pid_t) -> UInt64 {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, rebound)
            }
        }
        return result == 0 ? info.ri_phys_footprint : 0
    }

    private static func windowCounts() -> [pid_t: Int] {
        guard let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [:] }
        var result: [pid_t: Int] = [:]
        for window in raw {
            guard let owner = window[kCGWindowOwnerPID as String] as? NSNumber,
                  let layer = window[kCGWindowLayer as String] as? NSNumber,
                  layer.intValue == 0 else { continue }
            result[pid_t(owner.int32Value), default: 0] += 1
        }
        return result
    }
}
