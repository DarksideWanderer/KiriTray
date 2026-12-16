import AppKit
import CoreAudio

struct AppMix: Equatable {
    let process: SoundProcess
    let output: SoundDevice
    var level: Float = 1
    var muted = false
    var gain: Float { muted ? 0 : PlaybackVolume.sliderValue(level) }

    func renderGain(defaultOutput: AudioDeviceID?, master: SoundLevel?) -> Float {
        // The hardware handles nonzero master levels. Do not attenuate twice
        // or save the temporary master mute as the application's preference.
        if output.id == defaultOutput, master?.silencesMix == true { return 0 }
        return gain
    }
}

@MainActor
final class SoundStore: ObservableObject {
    static let shared = SoundStore()
    private let preferences: UserDefaults
    @Published private(set) var saved: [String: SavedMix] = [:]
    private static let settingsKey = "TAIO.sound.lastMix.v1"
    private static let automaticKey = "TAIO.sound.automatic"
    private let applications: ([SoundProcess]) -> [SoundProcess]
    private var saveTask: Task<Void, Never>?
    private var dirty = false
    @Published private(set) var automatic = false
    @Published private(set) var devices: [SoundDevice] = []
    @Published private(set) var resolvingDevices = true
    @Published private(set) var defaults: [SoundRole: AudioDeviceID] = [:]
    @Published private(set) var levels: [SoundRole: SoundLevel] = [:]
    @Published private(set) var playing: [SoundProcess] = []
    @Published private(set) var mixes: [AudioObjectID: AppMix] = [:]
    @Published private(set) var starting: AudioObjectID?
    @Published private(set) var failures: [AudioObjectID: String] = [:]
    @Published private(set) var signal: Set<AudioObjectID> = []
    @Published var message: String?
    private var sessions: [AudioObjectID: AppMixerSession] = [:]
    private var consumers = Set<UUID>()
    private var mixerConsumers = Set<UUID>()
    private var listeners = [SoundListener]()
    private struct ObservationPlan: Equatable {
        let defaults: [SoundRole: AudioDeviceID]
        let processes: Set<AudioObjectID>?
    }
    private var plan: ObservationPlan?
    private var powerObservers: [NSObjectProtocol] = []
    private var sleeping = false
    private var away = false
    private var pending: Task<Void, Never>?
    private var health: Task<Void, Never>?
    private var discovery: Task<Void, Never>?
    private var meter: Task<Void, Never>?
    private var generation = UUID()
    private var startTask: Task<Void, Never>?
    private var startDeadline: Task<Void, Never>?
    private var progress: [AudioObjectID: UInt32] = [:]
    private var needsMixer: Bool { automatic || !mixerConsumers.isEmpty }
    var observing: Bool { !sleeping && !away && (!consumers.isEmpty || needsMixer) }

    init(preferences: UserDefaults = .standard,
         applications: @escaping ([SoundProcess]) -> [SoundProcess] = { $0.filter(\.isApplication) }) {
        self.preferences = preferences
        self.applications = applications
        saved = SavedMix.decode(preferences.data(forKey: Self.settingsKey))
    }

    func activate() {
        guard powerObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            powerObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.powerChanged(name) }
            })
        }
        // Opening TAIO must not create a process tap before the user enables
        // the mixer. Individual apps still default to enabled within the mixer.
        automatic = preferences.bool(forKey: Self.automaticKey)
        refresh()
    }

    private func powerChanged(_ name: Notification.Name) {
        switch name {
        case NSWorkspace.willSleepNotification: sleeping = true
        case NSWorkspace.didWakeNotification: sleeping = false
        case NSWorkspace.sessionDidResignActiveNotification: away = true
        case NSWorkspace.sessionDidBecomeActiveNotification: away = false
        default: return
        }
        if sleeping || away { disconnectAll() }
        refresh()
    }

    func shutdown() {
        for token in powerObservers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        powerObservers.removeAll()
        automatic = false
        consumers.removeAll()
        mixerConsumers.removeAll()
        disconnectAll()
        refresh()
    }

    func setAutomatic(_ enabled: Bool) {
        guard automatic != enabled else { return }
        preferences.set(enabled, forKey: Self.automaticKey)
        automatic = enabled
        if !enabled { disconnectAll() }
        refresh()
    }

    func entries(pinned: Set<String>) -> [MixerEntry] {
        MixerEntry.ordered(saved: saved, playing: playing, connected: Set(mixes.keys), starting: starting,
                           failed: Set(failures.keys), signal: signal, pinned: pinned, automatic: automatic)
    }

    private func remember(_ apps: [SoundProcess]) {
        var additions = [String: SavedMix]()
        for app in apps {
            guard let key = app.bundleID, !key.isEmpty, !app.name.isEmpty else { continue }
            if let previous = saved[key]?.name, previous == app.name || app.name == key { continue }
            var item = saved[key] ?? SavedMix()
            item.name = app.name
            additions[key] = item
        }
        guard !additions.isEmpty else { return }
        saved.merge(additions) { _, next in next }
        scheduleSave()
    }

    private func scheduleSave() {
        dirty = true
        // Keep disk writes off the slider and audio callback paths.
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            self?.flushPreferences()
        }
    }

    private func flushPreferences() {
        saveTask?.cancel()
        saveTask = nil
        guard dirty, let data = try? JSONEncoder().encode(saved) else { return }
        preferences.set(data, forKey: Self.settingsKey)
        dirty = false
    }

    func show(_ token: UUID, mixer: Bool) {
        consumers.insert(token)
        if mixer { mixerConsumers.insert(token) } else { mixerConsumers.remove(token) }
        refresh()
        updateMeter()
    }

    func hide(_ token: UUID) {
        consumers.remove(token)
        mixerConsumers.remove(token)
        refresh()
        updateMeter()
    }

    private func updateMeter() {
        let visible = !mixerConsumers.isEmpty && !sessions.isEmpty
        for session in sessions.values { session.gain.monitor(visible) }
        guard visible else {
            meter?.cancel(); meter = nil
            if !signal.isEmpty { signal = [] }
            return
        }
        guard meter == nil else { return }
        meter = Task { [weak self] in
            var previous = Set<AudioObjectID>()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                guard let self else { return }
                let current = Set(self.sessions.compactMap { $0.value.gain.takeSignal() ? $0.key : nil })
                // Hold through a short speech pause to prevent jumping rows.
                let recent = current.union(previous).intersection(self.sessions.keys)
                previous = current
                if recent != self.signal { self.signal = recent }
            }
        }
    }

    private func reconcileDiscovery() {
        guard observing && needsMixer else {
            discovery?.cancel(); discovery = nil
            return
        }
        guard discovery == nil else { return }
        // HAL notifications are the fast path. Drivers occasionally omit one.
        // Avoid rebuilding devices, names or icons on an unchanged fallback tick.
        discovery = Task { [weak self] in
            while !Task.isCancelled {
                let interval = self?.mixerConsumers.isEmpty == true ? 5 : 2
                do { try await Task.sleep(for: .seconds(interval)) } catch { return }
                guard let self, self.starting == nil, self.plan?.processes != nil else { continue }
                let known = self.knownIDs, observed = self.observed
                let changed = try? await BackgroundWork.run {
                    let current = SoundHardware.ids(SoundHardware.system, kAudioHardwarePropertyProcessObjectList)
                    return Set(current) != known || observed.contains {
                        (SoundHardware.number($0.id, kAudioProcessPropertyIsRunningOutput) == 1) != $0.running
                    }
                }
                if changed == true && !Task.isCancelled { self.refresh() }
            }
        }
    }

    // Injected by the bundled application. Standalone audio checks can use
    // the same reconciliation logic without launching an XPC service.
    var readInventory: (@Sendable (Bool) async throws -> AudioInventory)?
    private var inventoryTask: Task<Void, Never>?
    private var inventoryRevision = 0
    private var routeRetries = 0
    private var observed = [SoundProcess]()
    private var knownIDs = Set<AudioObjectID>()

    private func scheduleRefresh() {
        guard observing, pending == nil else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(110))
            guard !Task.isCancelled else { return }
            self?.pending = nil
            self?.refresh()
        }
    }

    private func watch(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       _ scope: AudioObjectPropertyScope = SoundHardware.global) {
        if let entry = SoundListener(id, selector, scope, change: { [weak self] in self?.scheduleRefresh() }) {
            listeners.append(entry)
        }
    }

    func refresh() {
        guard starting == nil else { return }
        reconcileDiscovery()
        inventoryRevision &+= 1
        guard observing else {
            inventoryTask?.cancel(); inventoryTask = nil
            pending?.cancel(); pending = nil
            routeRetries = 0
            resolvingDevices = true
            listeners.removeAll()
            plan = nil
            observed = []
            playing = []
            devices = []
            levels = [:]
            defaults = [:]
            return
        }
        guard let readInventory else {
            applyInventory(.read(mixer: needsMixer, host: getpid()))
            return
        }
        // Coalesce device notifications while the worker is reading. A
        // previous snapshot cannot bring back audio after shutdown or sleep.
        guard inventoryTask == nil else { return }
        let revision = inventoryRevision, mixer = needsMixer
        inventoryTask = Task { [weak self] in
            let result: Result<AudioInventory, Error>
            do {
                let snapshot = try await readInventory(mixer)
                result = .success(try await BackgroundWork.run {
                    snapshot.resolvingDevices(SoundHardware.deviceID(forUID:))
                })
            } catch { result = .failure(error) }
            guard let self, !Task.isCancelled else { return }
            self.inventoryTask = nil
            guard self.observing, self.starting == nil else { return }
            if revision != self.inventoryRevision { self.refresh(); return }
            switch result {
            case .success(let inventory): self.applyInventory(inventory)
            case .failure(let error):
                self.resolvingDevices = false
                self.message = error.localizedDescription
            }
        }
    }

    private func applyInventory(_ inventory: AudioInventory) {
        // Always read the current output/mute state in the host immediately
        // before updating gains. Never apply a volume from an old snapshot.
        var newDefaults = [SoundRole: AudioDeviceID]()
        var newLevels = [SoundRole: SoundLevel]()
        for role in SoundRole.allCases {
            guard let id = SoundHardware.number(SoundHardware.system, role.selector), id != 0 else { continue }
            newDefaults[role] = id
            newLevels[role] = SoundHardware.level(id, role: role)
        }
        let routes = SoundRoutes(devices: inventory.devices, defaults: newDefaults, identify: SoundHardware.identifyDevice)
        let updatedDevices = routes.devices
        // Device-list and default-route notifications can arrive in either
        // order. Allow a short settling period, never poll a missing profile.
        let lostDefault = defaults.keys.contains { newDefaults[$0] == nil }
        if defaults != newDefaults || !routes.incomplete { routeRetries = 0 }
        let retry = (routes.incomplete || lostDefault) && routeRetries < 2
        if retry {
            routeRetries += 1
            scheduleRefresh()
        }
        knownIDs = inventory.ids
        let processes = inventory.processes
        let apps = applications(processes).filter { $0.bundleID?.isEmpty == false }
        observed = apps
        remember(apps)
        let running = apps.filter(\.running)
        let changed = defaults[.output] != newDefaults[.output] || devices != updatedDevices
        for (id, active) in mixes {
            let route = active.process.bundleID.flatMap { saved[$0]?.output(in: updatedDevices, fallback: newDefaults[.output]) }
            if !running.contains(active.process) || route != active.output.id || !updatedDevices.contains(active.output) {
                remove(id)
            }
        }
        // Retry only on a new stream, route change or explicit user action.
        if !failures.isEmpty {
            let remaining = failures.filter { id, _ in
                !changed && playing.contains(where: { $0.id == id && running.contains($0) })
            }
            if remaining != failures { failures = remaining }
        }
        if devices != updatedDevices { devices = updatedDevices }
        if defaults != newDefaults { defaults = newDefaults }
        if levels != newLevels { levels = newLevels }
        if resolvingDevices != retry { resolvingDevices = retry }
        syncMixGains()
        if playing != running { playing = running }
        let next = ObservationPlan(defaults: newDefaults, processes: needsMixer ? Set(processes.map(\.id)) : nil)
        if plan != next {
            plan = next
            listeners.removeAll()
            watch(SoundHardware.system, kAudioHardwarePropertyDevices)
            for role in SoundRole.allCases {
                watch(SoundHardware.system, role.selector)
                if let id = newDefaults[role], role != .alerts || id != newDefaults[.output] {
                    for key in [SoundHardware.volume, SoundHardware.mute, SoundHardware.balance, kAudioDevicePropertyVolumeScalar] {
                        watch(id, key, role.scope)
                    }
                }
            }
            if needsMixer {
                watch(SoundHardware.system, kAudioHardwarePropertyProcessObjectList)
                for process in processes { watch(process.id, kAudioProcessPropertyIsRunningOutput) }
            }
        }
        connectNext()
    }

    func select(_ device: SoundDevice, role: SoundRole) {
        guard devices.contains(device), device.roles.contains(role),
              SoundHardware.string(device.id, kAudioDevicePropertyDeviceUID) == device.uid else { refresh(); return }
        do {
            if role == .output { disconnectAll() }
            try SoundHardware.write(SoundHardware.system, key: role.selector, value: device.id)
            message = nil
        } catch { message = error.localizedDescription }
        scheduleRefresh()
    }

    func adjust(_ role: SoundRole, key: AudioObjectPropertySelector, value: Float) {
        guard let id = defaults[role], value.isFinite,
              SoundHardware.number(SoundHardware.system, role.selector) == id,
              let device = devices.first(where: { $0.id == id && $0.roles.contains(role) }),
              SoundHardware.string(id, kAudioDevicePropertyDeviceUID) == device.uid else { scheduleRefresh(); return }
        let current = SoundHardware.level(id, role: role)
        let bounded = min(1, max(0, value))
        let silencing = (key == SoundHardware.volume && PlaybackVolume.sliderValue(bounded) == 0)
            || (key == SoundHardware.mute && bounded > 0)
        if role == .output && silencing { syncMixGains(silence: true) }
        do {
            if key == SoundHardware.volume {
                try PlaybackVolume.apply(bounded, role: role, current: current) { change in
                    switch change {
                    case .volume(let scalar):
                        try SoundHardware.write(id, key: key, scope: role.scope, value: scalar)
                    case .mute(let muted):
                        try SoundHardware.write(id, key: SoundHardware.mute, scope: role.scope,
                                                value: UInt32(muted ? 1 : 0))
                    }
                }
            } else if key == SoundHardware.mute {
                if role != .input, bounded == 0, current.volume == 0 {
                    throw SoundFailure(L10n.tr("drag.volume.right.to.unmute"))
                }
                try SoundHardware.write(id, key: key, scope: role.scope, value: UInt32(bounded > 0 ? 1 : 0))
            } else {
                try SoundHardware.write(id, key: key, scope: role.scope, value: bounded)
            }
            message = nil
        } catch { message = error.localizedDescription }
        levels[role] = SoundHardware.level(id, role: role)
        // A just-written value may still read back as the previous volume.
        // Keep zero gain until the delayed refresh reconciles the device.
        if role == .output && !silencing { syncMixGains() }
        // Reconcile asynchronous drivers even if no property notification arrives.
        scheduleRefresh()
    }

    private func renderGain(_ mix: AppMix) -> Float {
        mix.renderGain(defaultOutput: defaults[.output], master: levels[.output])
    }

    private func syncMixGains(silence: Bool = false) {
        for (id, mix) in mixes {
            let silenced = silence && mix.output.id == defaults[.output]
            sessions[id]?.gain.set(silenced ? 0 : renderGain(mix))
        }
    }

    private func connectNext() {
        guard automatic, observing, starting == nil else { return }
        // Serialize HAL setup. Every completion refreshes membership before
        // choosing the next stream, including siblings of the same app.
        for source in playing where sessions[source.id] == nil && failures[source.id] == nil {
            guard let key = source.bundleID, let setting = saved[key], setting.enabled,
                  let route = setting.output(in: devices, fallback: defaults[.output]),
                  let output = devices.first(where: { $0.id == route }) else { continue }
            start(source, key: key, output: output, setting: setting)
            return
        }
    }

    private func start(_ process: SoundProcess, key: String, output: SoundDevice, setting: SavedMix) {
        starting = process.id
        let token = generation
        let session = AppMixerSession(process: process, output: output)
        let mix = AppMix(process: process, output: output, level: setting.level, muted: setting.muted)
        session.gain.set(renderGain(mix))
        connectingGain = session.gain
        startDeadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            guard let self, self.generation == token else { return }
            self.failures[process.id] = L10n.tr("timed.out.check.system.audio.recording.access.and")
            self.cancelStart()
            self.scheduleRefresh()
        }
        startTask = Task {
            defer {
                if generation == token {
                    startDeadline?.cancel(); startDeadline = nil
                    startTask = nil; starting = nil; connectingGain = nil
                    refresh()
                }
            }
            do {
                try await BackgroundWork.run { try session.start() }
                guard token == generation, let latest = saved[key], latest.enabled else { session.stop(); return }
                let current = AppMix(process: process, output: output, level: latest.level, muted: latest.muted)
                sessions[process.id] = session
                mixes[process.id] = current
                session.gain.set(renderGain(current))
                updateMeter()
                startHealthChecks()
            } catch {
                if token == generation { failures[process.id] = error.localizedDescription }
            }
        }
    }

    private var connectingGain: MixerGain?

    private func cancelStart() {
        generation = UUID()
        startTask?.cancel(); startTask = nil
        startDeadline?.cancel(); startDeadline = nil
        starting = nil
        connectingGain = nil
    }

    func update(_ key: String, level: Float? = nil, mute: Bool? = nil,
                outputUID: String? = nil, enabled: Bool? = nil) {
        guard var item = saved[key] else { return }
        if let level, level.isFinite { item.level = PlaybackVolume.sliderValue(level) }
        if let mute { item.muted = mute }
        if let enabled { item.bypassed = !enabled }
        if let outputUID { item.outputUID = outputUID }
        guard item != saved[key] else { return }
        saved[key] = item
        scheduleSave()
        let reconnect = outputUID != nil || enabled != nil
        for source in playing where source.bundleID == key {
            if reconnect {
                if starting == source.id { cancelStart() }
                if sessions[source.id] != nil { remove(source.id) }
                failures[source.id] = nil
            } else if var mix = mixes[source.id] {
                mix.level = item.level
                mix.muted = item.muted
                sessions[source.id]?.gain.set(renderGain(mix))
                mixes[source.id] = mix
            } else if starting == source.id,
                      let route = item.output(in: devices, fallback: defaults[.output]),
                      let output = devices.first(where: { $0.id == route }) {
                connectingGain?.set(renderGain(AppMix(process: source, output: output, level: item.level, muted: item.muted)))
            }
        }
        if reconnect { refresh() }
    }

    func retry(_ key: String) {
        for source in playing where source.bundleID == key { failures[source.id] = nil }
        refresh()
    }

    private func startHealthChecks() {
        guard health == nil else { return }
        health = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self else { break }
                for (id, session) in self.sessions {
                    let count = session.gain.renderCount
                    if session.gain.failed || self.progress[id] == count {
                        self.failures[id] = L10n.tr("no.compatible.audio.check.recording.access.and.output")
                        self.remove(id)
                        self.scheduleRefresh()
                    } else { self.progress[id] = count }
                }
            }
        }
    }

    private func remove(_ id: AudioObjectID) {
        progress.removeValue(forKey: id)
        sessions.removeValue(forKey: id)?.stop()
        mixes[id] = nil
        if signal.contains(id) { signal.remove(id) }
        if sessions.isEmpty {
            health?.cancel(); health = nil
            updateMeter()
        }
    }

    private func disconnectAll() {
        cancelStart()
        for id in Array(sessions.keys) { remove(id) }
        failures = [:]
        flushPreferences()
    }
}
