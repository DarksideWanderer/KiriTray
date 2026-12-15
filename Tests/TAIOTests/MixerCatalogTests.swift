import CoreAudio
import Foundation
import Testing
@testable import TAIO

struct MixerCatalogTests {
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
