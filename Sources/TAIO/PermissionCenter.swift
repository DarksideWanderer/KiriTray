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
        case .granted: "已授权"
        case .denied: "未授权"
        case .notDetermined: "尚未请求"
        case .requiresApproval: "需要在系统设置中确认"
        case .unavailable: "当前不可用"
        case .unknown: "手动核对"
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
                    errorMessage = "请在“登录项与扩展”中允许 TAIO 在后台运行：\(error.localizedDescription)"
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
            errorMessage = "无法打开对应的系统设置页面，请手动打开“系统设置 → 隐私与安全性”。"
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
                title: "辅助功能",
                shortDescription: "监听快捷键、读取窗口和自动操作",
                purpose: "用于 FlyKey、全局快捷键、自动粘贴、窗口与 Dock 操作。TAIO 只读取完成当前动作所需的信息，不记录键盘内容。",
                symbol: "accessibility",
                canRequestInApp: true,
                settingsActionTitle: "请求授权",
                usedBy: "FlyKey、iCopy、iDock、iTab、iBar"
            )
        case .screenRecording:
            PermissionDescriptor(
                id: id,
                title: "屏幕与系统音频录制",
                shortDescription: "截图、窗口识别、录屏与系统声音",
                purpose: "用于区域与窗口截图、屏幕录制、系统音频采集和窗口缩略图。窗口和菜单栏预览也会读取对应图像。应用混音仅处理所选进程的声音，首次启用时由系统单独确认。",
                symbol: "rectangle.dashed.badge.record",
                canRequestInApp: true,
                settingsActionTitle: "请求授权",
                usedBy: "截图与录屏、iDock、iTab、iBar"
            )
        case .microphone:
            PermissionDescriptor(
                id: id,
                title: "麦克风",
                shortDescription: "为录屏添加麦克风声音",
                purpose: "只有在你开启麦克风录制时采集声音；关闭选项后不会访问麦克风。",
                symbol: "mic",
                canRequestInApp: true,
                settingsActionTitle: "请求授权",
                usedBy: "截图与录屏"
            )
        case .inputMonitoring:
            PermissionDescriptor(
                id: id,
                title: "输入监控",
                shortDescription: "检测修饰键和鼠标操作",
                purpose: "用于检测双击 ⌘ 和 Finder 中的修饰键操作。快捷键本身通过系统接口注册。",
                symbol: "keyboard",
                canRequestInApp: true,
                settingsActionTitle: "请求授权",
                usedBy: "FlyKey、右键与 Finder 工具"
            )
        case .fullDiskAccess:
            PermissionDescriptor(
                id: id,
                title: "完全磁盘访问",
                shortDescription: "扫描受保护目录、应用残留和磁盘占用",
                purpose: "用于读取系统保护的目录、应用残留和部分磁盘空间统计。没有权限时仍可扫描已授权目录。",
                symbol: "externaldrive.badge.checkmark",
                canRequestInApp: false,
                settingsActionTitle: "打开系统设置",
                usedBy: "磁盘空间、应用管理、右键与 Finder 工具"
            )
        case .automation:
            PermissionDescriptor(
                id: id,
                title: "自动化",
                shortDescription: "执行深色模式、清倒废纸篓等系统动作",
                purpose: "用于少数系统没有公开直接接口的动作。每次动作都显示用途，不发送脚本内容到网络。",
                symbol: "gearshape.2",
                canRequestInApp: true,
                settingsActionTitle: "请求授权",
                usedBy: "系统监测、菜单栏快捷操作"
            )
        case .bluetooth:
            PermissionDescriptor(
                id: id,
                title: "蓝牙",
                shortDescription: "查看已配对设备和连接状态",
                purpose: "用于显示已配对蓝牙设备和连接状态。",
                symbol: "dot.radiowaves.left.and.right",
                canRequestInApp: true,
                settingsActionTitle: "请求授权",
                usedBy: "系统监测"
            )
        case .filesAndFolders:
            PermissionDescriptor(
                id: id,
                title: "文件与文件夹",
                shortDescription: "访问桌面、文稿、下载和用户选择的目录",
                purpose: "用于用户主动选择的文件操作。TAIO 不后台扫描整个磁盘，也不会上传文件内容。",
                symbol: "folder.badge.person.crop",
                canRequestInApp: false,
                settingsActionTitle: "打开系统设置",
                usedBy: "Finder 工具、磁盘、压缩解压"
            )
        case .loginItems:
            PermissionDescriptor(
                id: id,
                title: "登录项与后台项目",
                shortDescription: "登录 Mac 后自动启动 TAIO",
                purpose: "按需启用登录时启动。手动打开 TAIO 也可以使用各项功能。",
                symbol: "power",
                canRequestInApp: true,
                settingsActionTitle: "注册并打开设置",
                usedBy: "TAIO 启动设置"
            )
        case .notifications:
            PermissionDescriptor(
                id: id,
                title: "通知",
                shortDescription: "在后台完成操作后给出结果提醒",
                purpose: "用于截图保存、录屏完成、规则执行和错误提醒。关闭后仍可在 TAIO 主窗口查看结果。",
                symbol: "bell",
                canRequestInApp: false,
                settingsActionTitle: "打开系统设置",
                usedBy: "全局"
            )
        case .localNetwork:
            PermissionDescriptor(
                id: id,
                title: "本地网络",
                shortDescription: "在局域网内连接 TAIO 移动端或辅助设备",
                purpose: "仅用于未来移动端监控和设备通信。默认不启用，也不会自动广播设备信息。",
                symbol: "network",
                canRequestInApp: false,
                settingsActionTitle: "打开系统设置",
                usedBy: "移动端监控、局域网设备"
            )
        }
    }
}
