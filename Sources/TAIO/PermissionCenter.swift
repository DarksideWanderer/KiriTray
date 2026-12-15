import AppKit
import ApplicationServices
import AVFoundation
import CoreBluetooth
import Foundation
import IOKit.hid
import ServiceManagement

enum PermissionID: String, CaseIterable, Identifiable, Sendable {
    case accessibility
    case screenRecording
    case microphone
    case inputMonitoring
    case fullDiskAccess
    case automation
    case bluetooth
    case filesAndFolders
    case loginItems
    case notifications
    case localNetwork

    var id: String { rawValue }
}

enum PermissionStatus: Equatable, Sendable {
    case granted
    case denied
    case notDetermined
    case requiresApproval
    case unavailable
    case unknown

    var isGranted: Bool { self == .granted }
    var requiresAction: Bool { self == .denied || self == .notDetermined || self == .requiresApproval }

    var title: String {
        switch self {
        case .granted: L10n.tr("granted")
        case .denied: L10n.tr("denied")
        case .notDetermined: L10n.tr("not.requested")
        case .requiresApproval: L10n.tr("verify.in.system.settings")
        case .unavailable: L10n.tr("unavailable")
        case .unknown: L10n.tr("check.manually")
        }
    }
}

struct PermissionDescriptor: Identifiable, Sendable {
    let id: PermissionID
    let title: String
    let shortDescription: String
    let purpose: String
    let symbol: String
    let canRequestInApp: Bool
    let settingsActionTitle: String
    let usedBy: String
}

@MainActor
final class PermissionCenter: ObservableObject {
    @Published private(set) var statuses: [PermissionID: PermissionStatus] = [:]
    @Published var errorMessage: String?

    private var activationObserver: NSObjectProtocol?
    private var bluetoothPromptManager: CBCentralManager?

    init() {
        refresh()
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    deinit {
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
        }
    }

    var descriptors: [PermissionDescriptor] {
        PermissionID.allCases.map(Self.descriptor)
    }

    // Optional devices, startup and permissions without a status API never
    // block setup. Use the same plan for the list, summary and wizard.
    nonisolated static func guidedIDs(defaults: UserDefaults = .standard) -> Set<PermissionID> {
        let tab = defaults.object(forKey: "TAIO.iTab.enabled") as? Bool ?? true
        let dock = defaults.object(forKey: "TAIO.iDock.hoverEnabled") as? Bool ?? true
        let bar = defaults.object(forKey: "TAIO.iBar.monitorEnabled") as? Bool ?? true
        let fly = defaults.bool(forKey: "TAIO.FlyKey.enabled")
        let previews = defaults.object(forKey: "TAIO.iTab.previews") as? Bool ?? true
        var result = Set<PermissionID>()
        if tab || dock || bar || fly || defaults.bool(forKey: "clipboard.autoPaste") { result.insert(.accessibility) }
        if dock || (tab && previews) { result.insert(.screenRecording) }
        if fly { result.insert(.inputMonitoring) }
        return result
    }

    var guided: [PermissionDescriptor] {
        let ids = Self.guidedIDs()
        return descriptors.filter { ids.contains($0.id) && status(for: $0.id).requiresAction }
    }

    var missingCount: Int { guided.count }

    func status(for id: PermissionID) -> PermissionStatus {
        statuses[id] ?? .unknown
    }

    func refresh() {
        var updated: [PermissionID: PermissionStatus] = [:]
        for id in PermissionID.allCases {
            updated[id] = Self.readStatus(for: id)
        }
        statuses = updated
    }

    func request(_ id: PermissionID) async -> Bool {
        switch id {
        case .accessibility:
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)

        case .screenRecording:
            if !CGPreflightScreenCaptureAccess() {
                _ = CGRequestScreenCaptureAccess()
            }

        case .microphone:
            _ = await AVCaptureDevice.requestAccess(for: .audio)

        case .inputMonitoring:
            if IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted {
                _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            }

        case .bluetooth:
            if CBManager.authorization == .notDetermined {
                bluetoothPromptManager = CBCentralManager(delegate: nil, queue: .main)
            } else if CBManager.authorization != .allowedAlways {
                openSettings(for: id)
            }

        case .automation:
            requestAutomationAccess()

        case .loginItems:
            if SMAppService.mainApp.status != .enabled {
                do {
                    try SMAppService.mainApp.register()
                } catch {
                    errorMessage = L10n.tr("allow.taio.background.activity.in.login.items.extensions", "\(error.localizedDescription)")
                    openSettings(for: id)
                }
            }

        case .fullDiskAccess, .filesAndFolders, .notifications, .localNetwork:
            openSettings(for: id)
        }

        try? await Task.sleep(for: .milliseconds(350))
        refresh()
        return status(for: id).isGranted
    }

    func openSettings(for id: PermissionID) {
        let urls = Self.settingsURLs(for: id)
        openFirstAvailable(urls, index: 0)
    }

    private func openFirstAvailable(_ urls: [URL], index: Int) {
        guard urls.indices.contains(index) else {
            errorMessage = L10n.tr("open.system.settings.privacy.security.manually")
            return
        }
        NSWorkspace.shared.open(urls[index], configuration: .init()) { [weak self] application, error in
            guard application == nil || error != nil else { return }
            Task { @MainActor in self?.openFirstAvailable(urls, index: index + 1) }
        }
    }

    private func requestAutomationAccess() {
        let script = NSAppleScript(source: "tell application \"System Events\" to get name of first process")
        var error: NSDictionary?
        _ = script?.executeAndReturnError(&error)
        if error != nil {
            openSettings(for: .automation)
        }
    }

    private static func readStatus(for id: PermissionID) -> PermissionStatus {
        switch id {
        case .accessibility:
            return AXIsProcessTrusted() ? .granted : .denied

        case .screenRecording:
            return CGPreflightScreenCaptureAccess() ? .granted : .denied

        case .microphone:
            return mapAVAuthorization(AVCaptureDevice.authorizationStatus(for: .audio))

        case .inputMonitoring:
            switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
            case kIOHIDAccessTypeGranted: return .granted
            case kIOHIDAccessTypeDenied: return .denied
            default: return .notDetermined
            }

        case .fullDiskAccess:
            // macOS exposes no supported global FDA status API. A single readable
            // protected file does not prove access to all protected directories.
            return .unknown

        case .automation:
            return .unknown

        case .bluetooth:
            switch CBManager.authorization {
            case .allowedAlways: return .granted
            case .denied, .restricted: return .denied
            case .notDetermined: return .notDetermined
            @unknown default: return .unknown
            }

        case .filesAndFolders:
            return .unknown

        case .loginItems:
            switch SMAppService.mainApp.status {
            case .enabled: return .granted
            case .requiresApproval: return .requiresApproval
            case .notRegistered, .notFound: return .notDetermined
            @unknown default: return .unknown
            }

        case .notifications:
            return .unknown

        case .localNetwork:
            return .unknown
        }
    }

    private static func mapAVAuthorization(_ status: AVAuthorizationStatus) -> PermissionStatus {
        switch status {
        case .authorized: .granted
        case .denied, .restricted: .denied
        case .notDetermined: .notDetermined
        @unknown default: .unknown
        }
    }

    private static func settingsURLs(for id: PermissionID) -> [URL] {
        let modern: String
        let legacy: String?
        switch id {
        case .accessibility:
            modern = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility"
            legacy = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case .screenRecording:
            modern = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture"
            legacy = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case .microphone:
            modern = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Microphone"
            legacy = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        case .inputMonitoring:
            modern = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ListenEvent"
            legacy = "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
        case .fullDiskAccess:
            modern = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles"
            legacy = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        case .automation:
            modern = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Automation"
            legacy = "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
        case .bluetooth:
            modern = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Bluetooth"
            legacy = "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth"
        case .filesAndFolders:
            modern = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_FilesAndFolders"
            legacy = "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"
        case .loginItems:
            modern = "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
            legacy = "x-apple.systempreferences:com.apple.preference.users?LoginItems"
        case .notifications:
            modern = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
            legacy = nil
        case .localNetwork:
            modern = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_LocalNetwork"
            legacy = "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork"
        }
        return [modern, legacy].compactMap { $0 }.compactMap(URL.init(string:))
    }

    private static func descriptor(for id: PermissionID) -> PermissionDescriptor {
        switch id {
        case .accessibility:
            PermissionDescriptor(
                id: id,
                title: L10n.tr("accessibility"),
                shortDescription: L10n.tr("shortcuts.window.access.and.automation"),
                purpose: L10n.tr("used.by.flykey.shortcuts.auto.paste.windows.and"),
                symbol: "accessibility",
                canRequestInApp: true,
                settingsActionTitle: L10n.tr("request.access"),
                usedBy: "FlyKey、iCopy、iDock、iTab、iBar"
            )
        case .screenRecording:
            PermissionDescriptor(
                id: id,
                title: L10n.tr("screen.system.audio.recording"),
                shortDescription: L10n.tr("capture.window.detection.recording.and.system.audio"),
                purpose: L10n.tr("used.for.screenshots.recording.system.audio.window.and"),
                symbol: "rectangle.dashed.badge.record",
                canRequestInApp: true,
                settingsActionTitle: L10n.tr("request.access"),
                usedBy: L10n.tr("capture.idock.itab.ibar")
            )
        case .microphone:
            PermissionDescriptor(
                id: id,
                title: L10n.tr("microphone"),
                shortDescription: L10n.tr("add.microphone.audio.to.recordings"),
                purpose: L10n.tr("taio.accesses.the.microphone.only.when.microphone.recording"),
                symbol: "mic",
                canRequestInApp: true,
                settingsActionTitle: L10n.tr("request.access"),
                usedBy: L10n.tr("screen.capture")
            )
        case .inputMonitoring:
            PermissionDescriptor(
                id: id,
                title: L10n.tr("input.monitoring"),
                shortDescription: L10n.tr("detect.modifiers.and.mouse.actions"),
                purpose: L10n.tr("detect.double.and.finder.modifiers.shortcuts.register.through"),
                symbol: "keyboard",
                canRequestInApp: true,
                settingsActionTitle: L10n.tr("request.access"),
                usedBy: L10n.tr("flykey.and.finder.tools")
            )
        case .fullDiskAccess:
            PermissionDescriptor(
                id: id,
                title: L10n.tr("full.disk.access.permissioncenter"),
                shortDescription: L10n.tr("scan.protected.folders.leftovers.and.disk.usage"),
                purpose: L10n.tr("read.protected.folders.app.leftovers.and.disk.usage"),
                symbol: "externaldrive.badge.checkmark",
                canRequestInApp: false,
                settingsActionTitle: L10n.tr("open.system.settings"),
                usedBy: L10n.tr("disk.space.app.manager.and.finder.tools")
            )
        case .automation:
            PermissionDescriptor(
                id: id,
                title: L10n.tr("automation.findercontextsettings"),
                shortDescription: L10n.tr("toggle.dark.mode.empty.trash.and.other.system"),
                purpose: L10n.tr("used.for.actions.without.a.direct.system.api"),
                symbol: "gearshape.2",
                canRequestInApp: true,
                settingsActionTitle: L10n.tr("request.access"),
                usedBy: L10n.tr("system.monitor.and.menu.bar.actions")
            )
        case .bluetooth:
            PermissionDescriptor(
                id: id,
                title: L10n.tr("bluetooth"),
                shortDescription: L10n.tr("paired.devices.and.connection.status"),
                purpose: L10n.tr("show.paired.bluetooth.devices.and.connections"),
                symbol: "dot.radiowaves.left.and.right",
                canRequestInApp: true,
                settingsActionTitle: L10n.tr("request.access"),
                usedBy: L10n.tr("system.monitor")
            )
        case .filesAndFolders:
            PermissionDescriptor(
                id: id,
                title: L10n.tr("files.and.folders"),
                shortDescription: L10n.tr("access.desktop.documents.downloads.and.selected.folders"),
                purpose: L10n.tr("for.actions.you.choose.taio.does.not.scan"),
                symbol: "folder.badge.person.crop",
                canRequestInApp: false,
                settingsActionTitle: L10n.tr("open.system.settings"),
                usedBy: L10n.tr("finder.tools.disk.space.and.archives")
            )
        case .loginItems:
            PermissionDescriptor(
                id: id,
                title: L10n.tr("login.background.items"),
                shortDescription: L10n.tr("start.taio.when.you.log.in"),
                purpose: L10n.tr("optional.you.can.also.open.taio.manually"),
                symbol: "power",
                canRequestInApp: true,
                settingsActionTitle: L10n.tr("register.and.open.settings"),
                usedBy: L10n.tr("taio.startup.settings")
            )
        case .notifications:
            PermissionDescriptor(
                id: id,
                title: L10n.tr("notifications"),
                shortDescription: L10n.tr("notify.when.background.actions.finish"),
                purpose: L10n.tr("reports.saved.captures.recordings.rules.and.errors.results"),
                symbol: "bell",
                canRequestInApp: false,
                settingsActionTitle: L10n.tr("open.system.settings"),
                usedBy: L10n.tr("global")
            )
        case .localNetwork:
            PermissionDescriptor(
                id: id,
                title: L10n.tr("local.network"),
                shortDescription: L10n.tr("connect.mobile.or.companion.devices.over.lan"),
                purpose: L10n.tr("for.mobile.monitoring.and.device.communication.off.by"),
                symbol: "network",
                canRequestInApp: false,
                settingsActionTitle: L10n.tr("open.system.settings"),
                usedBy: L10n.tr("mobile.monitoring.and.lan.devices")
            )
        }
    }
}
