import CoreAudio
import Foundation

/// Only stable application identities are persisted. Empty outputUID follows
/// the current system output. Older records predate the name and bypass flag.
struct SavedMix: Codable, Equatable {
    var level: Float = 1
    var muted = false
    var outputUID = ""
    var name: String?
    var bypassed: Bool?

    var enabled: Bool { bypassed != true }
    var requestsSilence: Bool { muted || PlaybackVolume.sliderValue(level) == 0 }

    static func decode(_ data: Data?) -> [String: SavedMix] {
        guard let data, let values = try? JSONDecoder().decode([String: SavedMix].self, from: data) else { return [:] }
        var result: [String: SavedMix] = [:]
        for (bundle, var mix) in values where !bundle.isEmpty && (0...1).contains(mix.level) {
            let key = SoundProcess.applicationKey(bundle)
            mix.level = PlaybackVolume.sliderValue(mix.level)
            if key == bundle || result[key] == nil { result[key] = mix }
        }
        return result
    }

    func output(in devices: [SoundDevice], fallback: AudioDeviceID?) -> AudioDeviceID? {
        let outputs = devices.filter { $0.roles.contains(.output) }
        return outputs.first { $0.uid == outputUID }?.id ?? outputs.first { $0.id == fallback }?.id
    }
}

/// A mute tap is independent of playback and the current hardware route.
/// Keep it armed for short sounds from an otherwise idle helper.
enum MixerRoute: Equatable {
    case silence
    case playback(SoundDevice)

    static func desired(for process: SoundProcess, setting: SavedMix,
                        devices: [SoundDevice], fallback: AudioDeviceID?) -> Self? {
        guard setting.enabled else { return nil }
        if setting.requestsSilence { return .silence }
        guard process.running, let id = setting.output(in: devices, fallback: fallback),
              let device = devices.first(where: { $0.id == id }) else { return nil }
        return .playback(device)
    }
}

struct MixerEntry: Identifiable, Equatable {
    enum Status: String {
        case signal, running, silent, paused, connecting, bypassed, failed, muted

        var title: String {
            switch self {
            case .signal: L10n.tr("signal")
            case .running: L10n.tr("waiting")
            case .silent: L10n.tr("no.signal")
            case .paused: L10n.tr("idle")
            case .connecting: L10n.tr("connecting")
            case .bypassed: L10n.tr("original.audio")
            case .failed: L10n.tr("connection.failed")
            case .muted: L10n.tr("muted")
            }
        }
    }

    let id: String
    let setting: SavedMix
    let status: Status
    let priority: Int
    var name: String { setting.name ?? id }

    static func ordered(saved: [String: SavedMix], playing: [SoundProcess], connected: Set<AudioObjectID>,
                        starting: AudioObjectID?, failed: Set<AudioObjectID>, signal: Set<AudioObjectID>,
                        pinned: Set<String>, automatic: Bool) -> [MixerEntry] {
        let streams = Dictionary(grouping: playing, by: \.bundleID)
        return saved.map { key, setting -> MixerEntry in
            let ids = (streams[key] ?? []).map(\.id)
            let status: Status
            let priority: Int
            if ids.isEmpty {
                status = .paused
                priority = 3
            } else if !automatic || !setting.enabled {
                status = .bypassed
                priority = 1
            } else if !failed.isDisjoint(with: ids) {
                status = .failed
                priority = 1
            } else if let starting, ids.contains(starting) {
                status = .connecting
                priority = 1
            } else if setting.requestsSilence {
                let ready = connected.isSuperset(of: ids)
                status = ready ? .muted : .connecting
                priority = ready ? 2 : 1
            } else if !signal.isDisjoint(with: ids) {
                status = .signal
                priority = 0
            } else {
                status = connected.isDisjoint(with: ids) ? .running : .silent
                priority = 1
            }
            return MixerEntry(id: key, setting: setting, status: status, priority: priority)
        }.sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            if pinned.contains(lhs.id) != pinned.contains(rhs.id) { return pinned.contains(lhs.id) }
            let order = lhs.name.localizedStandardCompare(rhs.name)
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
    }
}
