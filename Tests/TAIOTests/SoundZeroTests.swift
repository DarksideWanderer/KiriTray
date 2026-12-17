import AppKit
import CoreAudio
import Testing
@testable import TAIO

struct SoundZeroTests {
    typealias Change = PlaybackVolume.Change

    @Test func menuSpeakerDistinguishesZeroFromHardwareMute() {
        for mute: Bool? in [nil, false, true] {
            let icon = OutputIndicator(SoundLevel(volume: 0, mute: mute))
            #expect(icon.symbol == "speaker.slash")
            #expect(icon == (mute == true ? .muted : .minimum))
        }
        #expect(OutputIndicator.minimum.title != OutputIndicator.muted.title)
        #expect(OutputIndicator(SoundLevel(volume: 0.75, mute: true)).symbol == "speaker.slash")
        #expect(OutputIndicator(SoundLevel(mute: true)).symbol == "speaker.slash")
    }

    @Test func menuSpeakerRecoversAndDoesNotRoundLiveSignalsDownToZero() {
        let changes: [SoundLevel] = [
            SoundLevel(volume: 0.5), SoundLevel(volume: 0), SoundLevel(volume: 0.001),
            SoundLevel(volume: 0.5, mute: true), SoundLevel(volume: 0.5, mute: false),
            SoundLevel(volume: 0, mute: true), SoundLevel()
        ]
        #expect(changes.map(OutputIndicator.init) == [.normal, .minimum, .normal, .muted, .normal, .muted, .normal])
        #expect(OutputIndicator.normal.symbol == "speaker.wave.2")
    }

    @Test @MainActor func statusButtonChangesImageAndRestoresItWithoutResizing() throws {
        let button = NSButton(frame: NSRect(x: 0, y: 0, width: 35, height: 22))
        let frame = button.frame
        OutputIndicator.normal.apply(to: button)
        let normal = try #require(button.image?.tiffRepresentation)
        OutputIndicator.minimum.apply(to: button)
        let minimum = try #require(button.image?.tiffRepresentation)
        #expect(normal != minimum)
        #expect(button.toolTip == OutputIndicator.minimum.title)
        OutputIndicator.muted.apply(to: button)
        #expect(button.image?.tiffRepresentation == minimum)
        #expect(button.toolTip == OutputIndicator.muted.title)
        OutputIndicator.normal.apply(to: button)
        #expect(button.image?.tiffRepresentation == normal)
        #expect(button.frame == frame)
    }

    private func writes(_ value: Float, _ role: SoundRole = .output,
                        from current: SoundLevel) throws -> [Change] {
        var changes = [Change]()
        try PlaybackVolume.apply(value, role: role, current: current) { changes.append($0) }
        return changes
    }

    @Test func minimumOnUnmutedSpeakerRequiresHardwareMute() throws {
        let minimum = SoundLevel(volume: 0, mute: false)
        #expect(minimum.atUnmutedMinimum)
        #expect(try writes(0, from: minimum) == [.mute(true), .volume(0)])
        let playing = SoundLevel(volume: 0.75, mute: false)
        #expect(try writes(0.004, from: playing) == [.mute(true), .volume(0)])
        #expect(try writes(0, .alerts, from: playing) == [.mute(true), .volume(0)])
        #expect(try writes(0.006, from: playing) == [.volume(0.006)])
        #expect(try writes(.nan, from: playing).isEmpty)
    }

    @Test func raisingFromZeroSetsLevelBeforeUnmutingAndRespectsExplicitMute() throws {
        let silent = SoundLevel(volume: 0, mute: true)
        #expect(!silent.atUnmutedMinimum)
        #expect(try writes(0, from: silent) == [.volume(0)])
        #expect(try writes(0.2, from: silent) == [.volume(0.2), .mute(false)])
        #expect(try writes(0.2, from: SoundLevel(volume: 0.3, mute: true)) == [.volume(0.2)])
        var attempted = [Change]()
        #expect(throws: SoundFailure.self) {
            try PlaybackVolume.apply(0.5, role: .output, current: silent) { change in
                attempted.append(change)
                throw SoundFailure("Volume unavailable")
            }
        }
        #expect(attempted == [.volume(0.5)])
    }

    @Test func rejectedMuteStillLowersVolumeAndReportsFailure() {
        var attempted = [Change]()
        #expect(throws: SoundFailure.self) {
            try PlaybackVolume.apply(0, role: .output, current: SoundLevel(volume: 1, mute: false)) { change in
                attempted.append(change)
                if change == .mute(true) { throw SoundFailure("Mute rejected") }
            }
        }
        #expect(attempted == [.mute(true), .volume(0)])
    }

    @Test func noImpliedMuteOnMicrophoneOrDeviceWithoutMuteControl() throws {
        let unsupported = SoundLevel(volume: 0)
        #expect(unsupported.atUnmutedMinimum)
        #expect(try writes(0, from: unsupported) == [.volume(0)])
        #expect(try writes(0, .input, from: SoundLevel(volume: 0.8, mute: false)) == [.volume(0)])
        #expect(try writes(0.004, .input, from: SoundLevel(volume: 0, mute: true)) == [.volume(0.004)])
    }

    @Test func masterSilenceIsScopedToTheRouteAndPreservesAppSettings() {
        let process = SoundProcess(id: 2, pid: 3, name: "Test", running: true)
        let device = SoundDevice(id: 1, uid: "out", name: "Speaker", roles: [.output])
        var mix = AppMix(process: process, route: .playback(device), level: 0.35)
        let minimum = SoundLevel(volume: 0, mute: false)
        let normal = SoundLevel(volume: 0.5, mute: false)
        #expect(mix.renderGain(defaultOutput: 1, master: minimum) == 0)
        #expect(mix.renderGain(defaultOutput: 1, master: SoundLevel(volume: 0.5, mute: true)) == 0)
        #expect(mix.renderGain(defaultOutput: 4, master: minimum) == 0.35)
        #expect(mix.renderGain(defaultOutput: 1, master: normal) == 0.35)
        #expect(mix.level == 0.35 && !mix.muted)
        mix.level = 0.003
        #expect(mix.renderGain(defaultOutput: 1, master: normal) == 0)
        mix.level = 0.35
        mix.muted = true
        #expect(mix.renderGain(defaultOutput: 1, master: normal) == 0)
    }

    @Test func silentBuffersAreClearedEvenForNonfiniteInputAndCountAsHealthy() {
        let control = MixerGain()
        var input: [Float] = [.nan, -.infinity, 1, -0.3]
        var output = Array(repeating: Float(1), count: 4)
        control.set(0)
        input.withUnsafeMutableBytes { source in
            output.withUnsafeMutableBytes { sink in
                var src = AudioBufferList(mNumberBuffers: 1, mBuffers: .init(mNumberChannels: 2, mDataByteSize: 16, mData: source.baseAddress))
                var dst = AudioBufferList(mNumberBuffers: 1, mBuffers: .init(mNumberChannels: 2, mDataByteSize: 16, mData: sink.baseAddress))
                control.render(&src, &dst)
            }
        }
        #expect(output == [0, 0, 0, 0])
        #expect(control.renderCount == 1 && !control.failed)
    }
}
