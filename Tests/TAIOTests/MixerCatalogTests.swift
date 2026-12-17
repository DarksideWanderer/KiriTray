import CoreAudio
import Foundation
import Testing
@testable import TAIO

struct MixerCatalogTests {
    private func editor(_ id: AudioObjectID, pid: pid_t = 111, running: Bool = false) -> SoundProcess {
        SoundProcess(id: id, pid: pid, name: "Code", running: running,
                     bundleID: SoundProcess.applicationKey("com.microsoft.VSCode.helper"))
    }

    @Test func idleHelpersUsePrivateMuteBeforePlaybackWithoutAnOutputDevice() throws {
        let helper = editor(42)
        #expect(helper.bundleID == "com.microsoft.VSCode")
        for setting in [SavedMix(level: 0), SavedMix(level: 0.004), SavedMix(muted: true)] {
            let route = try #require(MixerRoute.desired(for: helper, setting: setting, devices: [], fallback: nil))
            #expect(route == .silence)
            let tap = AppMixerSession(process: helper, route: route).tapDescription()
            #expect(tap.isPrivate && !tap.isExclusive)
            #expect(tap.processes == [42])
            #expect(tap.muteBehavior == .muted)
        }
        #expect(MixerRoute.desired(for: helper, setting: SavedMix(), devices: [], fallback: nil) == nil)
        #expect(MixerRoute.desired(for: helper, setting: SavedMix(muted: true, bypassed: true),
                                   devices: [], fallback: nil) == nil)
    }

    @Test func muteSurvivesStartStopAndRouteChangesButNotPIDReuse() {
        let idle = editor(42)
        let playing = editor(42, running: true)
        let device = SoundDevice(id: 23, uid: "speaker", name: "Speaker", roles: [.output])
        #expect(idle.sameSource(as: playing))
        #expect(!idle.sameSource(as: editor(42, pid: 222)))
        #expect(!idle.sameSource(as: editor(43)))
        for source in [idle, playing] {
            #expect(MixerRoute.desired(for: source, setting: SavedMix(muted: true, outputUID: "previous"),
                                       devices: [device], fallback: 23) == .silence)
        }
        let playback = MixerRoute.desired(for: playing, setting: SavedMix(level: 0.35), devices: [device], fallback: 23)
        #expect(playback == .playback(device))
        #expect(AppMixerSession(process: playing, route: .playback(device)).tapDescription().muteBehavior == .mutedWhenTapped)
    }

    @Test func muteAttachesItsTapWithoutAddingHardwareOrStartingPlayback() throws {
        let session = AppMixerSession(process: editor(42), route: .silence)
        let tap = session.tapDescription()
        let spec = session.aggregateDescription(for: tap)
        let taps = try #require(spec[kAudioAggregateDeviceTapListKey] as? [[String: Any]])
        #expect(taps.count == 1)
        #expect(taps.first?[kAudioSubTapUIDKey] as? String == tap.uuid.uuidString)
        #expect(spec[kAudioAggregateDeviceIsPrivateKey] as? Bool == true)
        #expect(spec[kAudioAggregateDeviceMainSubDeviceKey] == nil)
        #expect(spec[kAudioAggregateDeviceSubDeviceListKey] == nil)
        #expect(spec[kAudioAggregateDeviceTapAutoStartKey] == nil)
        let uid = try #require(spec[kAudioAggregateDeviceUIDKey] as? String)
        #expect(!SoundDevice.isUserDevice(uid))
    }

    @Test func allHelpersMustBeConnectedBeforeReportingMuted() {
        let saved = ["com.microsoft.VSCode": SavedMix(level: 0)]
        func status(_ connected: Set<AudioObjectID>, failed: Set<AudioObjectID> = []) -> MixerEntry.Status? {
            MixerEntry.ordered(saved: saved, playing: [editor(42), editor(43, pid: 222, running: true)],
                               connected: connected, starting: nil, failed: failed, signal: [],
                               pinned: [], automatic: true).first?.status
        }
        #expect(status([]) == .connecting)
        #expect(status([42]) == .connecting)
        #expect(status([42], failed: [43]) == .failed)
        #expect(status([42, 43]) == .muted)
    }

    @Test func legacyHelperUsesOneStableSettingAndFollowsMissingDevice() throws {
        let data = Data(#"{"com.google.Chrome.helper":{"level":0.4,"muted":true,"outputUID":"old"}}"#.utf8)
        let saved = SavedMix.decode(data)
        let chrome = try #require(saved["com.google.Chrome"])
        #expect(chrome.enabled && chrome.muted && chrome.level == 0.4)
        let devices = [SoundDevice(id: 2, uid: "new", name: "New", roles: [.output])]
        #expect(chrome.output(in: devices, fallback: 2) == 2)
        #expect(chrome.outputUID == "old")
        #expect(SoundProcess.applicationKey("org.helperkit.app") == "org.helperkit.app")
    }

    @Test func signalOutranksPinnedSilenceAndRowsSurviveAllStops() {
        let saved = ["player": SavedMix(name: "Player"), "quiet": SavedMix(name: "A"),
                     "off": SavedMix(level: 0), "paused": SavedMix(level: 0.2)]
        let playing = ["quiet", "player", "player", "off"].enumerated().map { n, key in
            SoundProcess(id: UInt32(n + 1), pid: Int32(n + 10), name: key, running: true, bundleID: key)
        }
        let result = MixerEntry.ordered(saved: saved, playing: playing, connected: [1, 2, 3, 4],
                                        starting: nil, failed: [], signal: [3, 4], pinned: ["paused", "quiet"], automatic: true)
        #expect(result.map(\.id) == ["player", "quiet", "off", "paused"])
        #expect(result.map(\.status) == [.signal, .silent, .muted, .paused])
        let paused = MixerEntry.ordered(saved: saved, playing: [], connected: [], starting: nil,
                                       failed: [], signal: [], pinned: [], automatic: true)
        #expect(paused.count == 4)
        #expect(paused.allSatisfy { $0.status == .paused })
    }

    @Test func signalDetectionDoesNotChangeZeroOutputOrRunWhenHidden() {
        let gain = MixerGain()
        gain.set(0)
        var output: [Float] = [1, 1]
        func play(_ value: Float) {
            var input: [Float] = [0, value]
            input.withUnsafeMutableBytes { src in
                output.withUnsafeMutableBytes { dst in
                    var a = AudioBufferList(mNumberBuffers: 1, mBuffers: .init(mNumberChannels: 2, mDataByteSize: 8, mData: src.baseAddress))
                    var b = AudioBufferList(mNumberBuffers: 1, mBuffers: .init(mNumberChannels: 2, mDataByteSize: 8, mData: dst.baseAddress))
                    gain.render(&a, &b)
                }
            }
        }
        play(0.8)
        #expect(!gain.takeSignal())
        gain.monitor(true)
        play(0)
        #expect(!gain.takeSignal())
        play(0.2)
        #expect(gain.takeSignal())
        #expect(!gain.takeSignal())
        #expect(output == [0, 0])
        gain.monitor(false)
        play(0.3)
        #expect(!gain.takeSignal())
    }
}
