import AppKit
import AudioToolbox
import CoreAudio

enum SoundRole: String, CaseIterable, Identifiable, Codable, Sendable {
    case output, input, alerts

    var title: String {
        switch self {
        case .output: L10n.tr("output")
        case .input: L10n.tr("input")
        case .alerts: L10n.tr("alerts")
        }
    }
    var id: Self { self }
    var scope: AudioObjectPropertyScope {
        self == .input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput
    }
    var selector: AudioObjectPropertySelector {
        switch self {
        case .output: kAudioHardwarePropertyDefaultOutputDevice
        case .input: kAudioHardwarePropertyDefaultInputDevice
        case .alerts: kAudioHardwarePropertyDefaultSystemOutputDevice
        }
    }
}

struct SoundDevice: Identifiable, Equatable, Codable, Sendable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let roles: Set<SoundRole>

    static func isUserDevice(_ uid: String) -> Bool {
        !uid.isEmpty && !uid.hasPrefix("com.darkside.TAIO.mix.")
    }
}

/// A USB/Bluetooth profile can become the system default before the device
/// list reports its streams. Only a live default can fill that gap.
struct SoundRoutes {
    let devices: [SoundDevice]
    let incomplete: Bool

    init(devices: [SoundDevice], defaults: [SoundRole: AudioDeviceID],
         identify: (AudioDeviceID) -> (uid: String, name: String?)?) {
        var result = devices
        var missing = false
        for id in Set(defaults.values) where id != kAudioObjectUnknown {
            let roles = Set(defaults.compactMap { $0.value == id ? $0.key : nil })
            if let device = result.first(where: { $0.id == id }), roles.isSubset(of: device.roles) { continue }
            missing = true
            guard let current = identify(id), SoundDevice.isUserDevice(current.uid) else { continue }
            let known = result.first { $0.uid == current.uid }
            result.removeAll { $0.id == id || $0.uid == current.uid }
            result.append(SoundDevice(id: id, uid: current.uid, name: current.name ?? known?.name ?? current.uid,
                                      roles: roles.union(known?.roles ?? [])))
        }
        self.devices = missing ? result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } : result
        incomplete = missing
    }
}

struct SoundLevel: Equatable {
    var volume: Float?
    var mute: Bool?
    var balance: Float?

    var atUnmutedMinimum: Bool { volume == 0 && mute != true }
    var silencesMix: Bool { volume == 0 || mute == true }
}

/// Only an explicit slider gesture may change the device mute bit.
/// Some devices still pass a signal at the bottom of their volume range.
enum PlaybackVolume {
    enum Change: Equatable {
        case volume(Float)
        case mute(Bool)
    }

    static func sliderValue(_ value: Float) -> Float {
        // Match the whole-percent display. Never round a live signal down to "0%".
        value < 0.005 ? 0 : min(1, value)
    }

    static func apply(_ value: Float, role: SoundRole, current: SoundLevel,
                      write: (Change) throws -> Void) throws {
        guard value.isFinite else { return }
        guard role != .input else {
            try write(.volume(min(1, max(0, value))))
            return
        }
        let target = sliderValue(value)
        if target == 0 {
            // Lower the volume even when a driver rejects the mute write.
            var muteRejected = false
            if current.mute == false {
                do { try write(.mute(true)) } catch { muteRejected = true }
            }
            try write(.volume(0))
            if muteRejected { throw SoundFailure(L10n.tr("volume.is.at.minimum.but.mute.failed.sound")) }
        } else {
            // Never release mute at the previous (possibly loud) volume.
            try write(.volume(target))
            if current.mute == true && current.volume == 0 { try write(.mute(false)) }
        }
    }
}

struct SoundProcess: Identifiable, Equatable, Codable, Sendable {
    let id: AudioObjectID
    let pid: pid_t
    let name: String
    let running: Bool
    var bundleID: String? = nil
    var isApplication = true

    func sameSource(as other: SoundProcess) -> Bool {
        id == other.id && pid == other.pid && bundleID == other.bundleID
    }

    // Chromium audio services use a different PID and HAL object for every
    // relaunch. Settings and rows belong to the parent, taps to each stream.
    static func applicationKey(_ bundle: String) -> String {
        guard let end = bundle.range(of: ".helper", options: [.caseInsensitive, .backwards]),
              end.lowerBound != bundle.startIndex,
              end.upperBound == bundle.endIndex || bundle[end.upperBound] == "." else { return bundle }
        return String(bundle[..<end.lowerBound])
    }
}

struct SoundFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
    static func check(_ status: OSStatus, _ operation: String) throws {
        if status != noErr { throw SoundFailure(L10n.tr("failed", "\(operation)", "\(status)")) }
    }
}

struct AudioInventory: Codable, Sendable {
    let devices: [SoundDevice]
    let ids: Set<AudioObjectID>
    let processes: [SoundProcess]

    // A HAL object number from an XPC snapshot is not a persistent identity.
    // Resolve UIDs in the process that will display and control these devices.
    func resolvingDevices(_ localID: (String) -> AudioDeviceID?) -> AudioInventory {
        var seen = Set<AudioDeviceID>()
        let local = devices.compactMap { device -> SoundDevice? in
            guard SoundDevice.isUserDevice(device.uid),
                  let id = localID(device.uid), id != kAudioObjectUnknown,
                  seen.insert(id).inserted else { return nil }
            return SoundDevice(id: id, uid: device.uid, name: device.name, roles: device.roles)
        }
        return AudioInventory(devices: local, ids: ids, processes: processes)
    }

    // An XPC worker's process object IDs can be missing or point to different
    // processes in the host. Only carry app metadata across the PID match.
    // Keep the full local list (including the host) for the discovery check.
    func resolvingProcesses(localIDs: Set<AudioObjectID>, host: pid_t, pid: (AudioObjectID) -> pid_t?,
                            running: (AudioObjectID) -> Bool?) -> AudioInventory {
        let ids = localIDs.subtracting([kAudioObjectUnknown])
        var byPID = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        let local = ids.sorted().compactMap { id -> SoundProcess? in
            guard let owner = pid(id), owner > 0, owner != host,
                  let app = byPID[owner], let playing = running(id) else { return nil }
            byPID.removeValue(forKey: owner)
            return SoundProcess(id: id, pid: owner, name: app.name, running: playing,
                                bundleID: app.bundleID, isApplication: app.isApplication)
        }
        return AudioInventory(devices: devices, ids: ids, processes: local)
    }

    func resolvedForHost(mixer: Bool) -> AudioInventory {
        let local = resolvingDevices(SoundHardware.deviceID(forUID:))
        guard mixer else { return AudioInventory(devices: local.devices, ids: [], processes: []) }
        let ids = SoundHardware.ids(SoundHardware.system, kAudioHardwarePropertyProcessObjectList)
        return local.resolvingProcesses(localIDs: Set(ids), host: getpid(), pid: SoundHardware.processPID,
                                        running: SoundHardware.isPlaying)
    }

    static func read(mixer: Bool, host: pid_t) -> AudioInventory {
        let devices = SoundHardware.devices()
        guard mixer else { return AudioInventory(devices: devices, ids: [], processes: []) }
        let ids = Set(SoundHardware.ids(SoundHardware.system, kAudioHardwarePropertyProcessObjectList))
        let processes = SoundHardware.processes().filter { $0.pid != host }
        return AudioInventory(devices: devices, ids: ids, processes: processes)
    }
}

enum SoundHardware {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let volume = kAudioHardwareServiceDeviceProperty_VirtualMainVolume
    static let balance = kAudioHardwareServiceDeviceProperty_VirtualMainBalance
    static let mute = kAudioDevicePropertyMute
    static let global = kAudioObjectPropertyScopeGlobal

    static func address(_ key: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = global) -> AudioObjectPropertyAddress {
        .init(mSelector: key, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func read<T>(_ id: AudioObjectID, _ key: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = global, initial: T) -> T? {
        var property = address(key, scope)
        var size = UInt32(MemoryLayout<T>.size)
        var value = initial
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(id, &property, 0, nil, &size, $0)
        }
        return status == noErr && size == MemoryLayout<T>.size ? value : nil
    }

    static func number(_ id: AudioObjectID, _ key: AudioObjectPropertySelector,
                       _ scope: AudioObjectPropertyScope = global) -> UInt32? {
        read(id, key, scope, initial: UInt32(0))
    }

    static func string(_ id: AudioObjectID, _ key: AudioObjectPropertySelector) -> String? {
        guard let raw = read(id, key, initial: Optional<Unmanaged<CFString>>.none) ?? nil else { return nil }
        return raw.takeRetainedValue() as String
    }

    static func deviceID(forUID uid: String) -> AudioDeviceID? {
        var property = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: id))
        let status = withUnsafePointer(to: uid as CFString) { qualifier in
            AudioObjectGetPropertyData(system, &property, UInt32(MemoryLayout<CFString>.size),
                                       qualifier, &size, &id)
        }
        return status == noErr && id != kAudioObjectUnknown ? id : nil
    }

    static func identifyDevice(_ id: AudioDeviceID) -> (uid: String, name: String?)? {
        guard let uid = string(id, kAudioDevicePropertyDeviceUID), SoundDevice.isUserDevice(uid),
              number(id, kAudioDevicePropertyDeviceIsAlive) != 0 else { return nil }
        return (uid, string(id, kAudioObjectPropertyName))
    }

    static func ids(_ id: AudioObjectID, _ key: AudioObjectPropertySelector,
                    _ scope: AudioObjectPropertyScope = global) -> [AudioObjectID] {
        var prop = address(key, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &prop, 0, nil, &size) == noErr,
              size > 0, size.isMultiple(of: 4), size <= 1_048_576 else { return [] }
        var result = [UInt32](repeating: 0, count: Int(size / 4))
        let status = result.withUnsafeMutableBytes { AudioObjectGetPropertyData(id, &prop, 0, nil, &size, $0.baseAddress!) }
        guard status == noErr else { return [] }
        return Array(result.prefix(Int(size / 4))).filter { $0 != kAudioObjectUnknown }
    }

    static func settable(_ id: AudioObjectID, _ key: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> Bool {
        var property = address(key, scope)
        var result = DarwinBoolean(false)
        return AudioObjectHasProperty(id, &property) &&
            AudioObjectIsPropertySettable(id, &property, &result) == noErr && result.boolValue
    }

    static func write<T>(_ id: AudioObjectID, key: AudioObjectPropertySelector,
                         scope: AudioObjectPropertyScope = global, value: T) throws {
        guard settable(id, key, scope) else { throw SoundFailure(L10n.tr("unsupported.by.this.device")) }
        var property = address(key, scope)
        let status = withUnsafePointer(to: value) {
            AudioObjectSetPropertyData(id, &property, 0, nil, UInt32(MemoryLayout<T>.size), $0)
        }
        try SoundFailure.check(status, L10n.tr("change.audio.settings"))
    }

    static func devices() -> [SoundDevice] {
        ids(system, kAudioHardwarePropertyDevices).compactMap { id in
            guard let device = identifyDevice(id) else { return nil }
            let roles = SoundRole.allCases.filter { role in
                let key = role == .alerts ? kAudioDevicePropertyDeviceCanBeDefaultSystemDevice : kAudioDevicePropertyDeviceCanBeDefaultDevice
                return number(id, key, role.scope) == 1 && !ids(id, kAudioDevicePropertyStreams, role.scope).isEmpty
            }
            guard !roles.isEmpty else { return nil }
            return SoundDevice(id: id, uid: device.uid, name: device.name ?? device.uid, roles: Set(roles))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // The menu indicator can show read-only devices too. Do not expose a
    // writable slider for them or mistake a missing property for zero.
    static func outputIndicatorLevel() -> SoundLevel {
        guard let id = number(system, SoundRole.output.selector), id != 0 else { return SoundLevel() }
        let scope = SoundRole.output.scope
        let scalar = read(id, volume, scope, initial: Float(0))
            ?? read(id, kAudioDevicePropertyVolumeScalar, scope, initial: Float(0))
        return SoundLevel(volume: scalar.flatMap { (0...1).contains($0) ? $0 : nil },
                          mute: number(id, mute, scope).map { $0 != 0 })
    }

    static func level(_ id: AudioDeviceID, role: SoundRole) -> SoundLevel {
        func scalar(_ key: AudioObjectPropertySelector) -> Float? {
            guard settable(id, key, role.scope), let v = read(id, key, role.scope, initial: Float(0)),
                  v.isFinite && (0...1).contains(v) else { return nil }
            return v
        }
        let muted = settable(id, mute, role.scope) ? number(id, mute, role.scope).map { $0 != 0 } : nil
        return SoundLevel(volume: scalar(volume), mute: muted, balance: role == .output ? scalar(balance) : nil)
    }

    static func processPID(_ id: AudioObjectID) -> pid_t? {
        guard let raw = number(id, kAudioProcessPropertyPID), raw > 0 else { return nil }
        return pid_t(exactly: raw)
    }

    static func isPlaying(_ id: AudioObjectID) -> Bool? {
        number(id, kAudioProcessPropertyIsRunningOutput).map { $0 == 1 }
    }

    static func processes() -> [SoundProcess] {
        let apps = NSWorkspace.shared.runningApplications
        let owners = Dictionary(apps.compactMap { app in app.bundleIdentifier.map { ($0, app) } },
                                uniquingKeysWith: { first, _ in first })
        return ids(system, kAudioHardwarePropertyProcessObjectList).compactMap { id in
            guard let pid = processPID(id), pid != ProcessInfo.processInfo.processIdentifier else { return nil }
            let app = NSRunningApplication(processIdentifier: pid)
            let bundle = app?.bundleIdentifier ?? string(id, kAudioProcessPropertyBundleID) ?? ""
            var key = SoundProcess.applicationKey(bundle)
            if bundle == "com.apple.WebKit.GPU", let name = app?.localizedName,
               let owner = apps.first(where: { $0.activationPolicy == .regular &&
                   $0.localizedName.map { name == $0 + " Graphics and Media" } == true }) {
                key = owner.bundleIdentifier ?? key
            }
            let owner = owners[key] ?? app
            let isApp = !key.isEmpty && key != "com.darkside.TAIO" &&
                (owner?.activationPolicy == .regular ||
                 (owner?.bundleURL?.pathExtension == "app" && !key.hasPrefix("com.apple.")) ||
                 (key != bundle && bundle.hasPrefix(key + ".helper")))
            let name = owner?.localizedName ?? (key.isEmpty ? L10n.tr("process", "\(pid)") : key)
            return SoundProcess(id: id, pid: pid, name: name, running: isPlaying(id) == true,
                                bundleID: key.isEmpty ? nil : key, isApplication: isApp)
        }.sorted { $0.name == $1.name ? $0.id < $1.id : $0.name < $1.name }
    }
}

/// Property listeners are removed as a group when the last consumer leaves.
final class SoundListener {
    private let id: AudioObjectID
    private var property: AudioObjectPropertyAddress
    private let block: AudioObjectPropertyListenerBlock

    init?(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
          _ scope: AudioObjectPropertyScope, change: @escaping () -> Void) {
        self.id = id
        property = SoundHardware.address(selector, scope)
        block = { _, _ in change() }
        guard AudioObjectHasProperty(id, &property),
              AudioObjectAddPropertyListenerBlock(id, &property, .main, block) == noErr else { return nil }
    }
    deinit { AudioObjectRemovePropertyListenerBlock(id, &property, .main, block) }
}
