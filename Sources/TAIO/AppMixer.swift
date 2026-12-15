import CoreAudio
import Foundation
import Synchronization

/// Only the render block touches the sample buffers. The UI exchanges a
/// single atomic gain and never owns or queues any audio data.
final class MixerGain: Sendable {
    private let bits = Atomic<UInt32>(Float(1).bitPattern)
    private let invalid = Atomic<Bool>(false)
    private let callbacks = Atomic<UInt32>(0)
    private let monitoring = Atomic<Bool>(false)
    private let signal = Atomic<Bool>(false)

    func monitor(_ visible: Bool) {
        monitoring.store(visible, ordering: .relaxed)
        if !visible { signal.store(false, ordering: .relaxed) }
    }

    func takeSignal() -> Bool { signal.exchange(false, ordering: .relaxed) }
    var failed: Bool { invalid.load(ordering: .relaxed) }
    var renderCount: UInt32 { callbacks.load(ordering: .relaxed) }
    var hasStarted: Bool { renderCount != 0 }

    func set(_ gain: Float) {
        let bounded = gain.isFinite ? min(1, max(0, gain)) : 1
        bits.store(bounded.bitPattern, ordering: .relaxed)
    }

    /// Only 32-bit float mono/stereo, packed or split into mono buffers.
    /// Reject other layouts rather than playing an unrelated input.
    func render(_ input: UnsafePointer<AudioBufferList>, _ output: UnsafeMutablePointer<AudioBufferList>) {
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let destination = UnsafeMutableAudioBufferListPointer(output)
        for buffer in destination {
            if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
        }
        guard source.count == 1 || source.count == 2, destination.count == 1 || destination.count == 2 else {
            invalid.store(true, ordering: .relaxed)
            return
        }
        let gain = Float(bitPattern: bits.load(ordering: .relaxed))
        let inStride = source.count == 2 ? 1 : Int(source[0].mNumberChannels)
        let outStride = destination.count == 2 ? 1 : Int(destination[0].mNumberChannels)
        guard inStride == 2 || source.count == 2, outStride == 2 || destination.count == 2 else {
            invalid.store(true, ordering: .relaxed)
            return
        }
        // Only while a panel is open, remember whether this interval contained
        // non-silent source audio. No buffers, RMS history or main-thread calls.
        let check = monitoring.load(ordering: .relaxed) && !signal.load(ordering: .relaxed)
        var detected = false
        var rendered = 0
        for channel in 0..<2 {
            let a = source[source.count == 2 ? channel : 0]
            let b = destination[destination.count == 2 ? channel : 0]
            guard a.mNumberChannels == inStride, b.mNumberChannels == outStride,
                  let read = a.mData?.assumingMemoryBound(to: Float.self),
                  let write = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let frames = min(Int(a.mDataByteSize) / (4 * inStride), Int(b.mDataByteSize) / (4 * outStride))
            if frames > 0 { rendered += 1 }
            if check && !detected {
                for frame in 0..<frames {
                    if abs(read[frame * inStride + channel % inStride]) > 0.00001 {
                        detected = true
                        break
                    }
                }
            }
            // The destination is already zeroed. Multiplying a non-finite input
            // by zero would still write NaNs. Keep counting healthy callbacks.
            if gain == 0 { continue }
            for frame in 0..<frames {
                write[frame * outStride + channel % outStride] = read[frame * inStride + channel % inStride] * gain
            }
        }
        if detected { signal.store(true, ordering: .relaxed) }
        if rendered == 2 { callbacks.wrappingAdd(1, ordering: .relaxed) }
    }
}

/// A private aggregate contains only the selected process tap and the chosen
/// stereo output. Never replace the user's default device. Teardown order is
/// IO, aggregate, tap so normal playback resumes on failure and on exit.
final class AppMixerSession {
    let process: SoundProcess
    let output: SoundDevice
    let gain = MixerGain()
    private var tap = AudioObjectID(0)
    private var aggregate = AudioObjectID(0)
    private var proc: AudioDeviceIOProcID?

    init(process: SoundProcess, output: SoundDevice) {
        self.process = process
        self.output = output
    }

    func start() throws {
        guard tap == 0, process.pid != ProcessInfo.processInfo.processIdentifier,
              SoundHardware.number(process.id, kAudioProcessPropertyPID) == UInt32(process.pid),
              SoundHardware.number(process.id, kAudioProcessPropertyIsRunningOutput) == 1,
              SoundHardware.string(output.id, kAudioDevicePropertyDeviceUID) == output.uid else {
            throw SoundFailure("应用已停止播放或设备已断开，请刷新。")
        }
        let desc = CATapDescription(stereoMixdownOfProcesses: [process.id])
        desc.name = "TAIO · " + process.name
        desc.isPrivate = true
        desc.muteBehavior = .mutedWhenTapped
        do {
            try SoundFailure.check(AudioHardwareCreateProcessTap(desc, &tap), "连接应用声音，请检查系统音频录制权限")
            let spec: [String: Any] = [
                kAudioAggregateDeviceUIDKey: "com.darkside.TAIO.mix." + UUID().uuidString,
                kAudioAggregateDeviceNameKey: "TAIO · " + process.name,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceMainSubDeviceKey: output.uid,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output.uid, kAudioSubDeviceInputChannelsKey: 0]],
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: desc.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]]
            ]
            try SoundFailure.check(AudioHardwareCreateAggregateDevice(spec as CFDictionary, &aggregate), "建立混音设备")
            guard SoundHardware.ids(aggregate, kAudioAggregateDevicePropertySubTapList).count == 1,
                  Self.stereo(aggregate, scope: kAudioObjectPropertyScopeInput),
                  Self.stereo(aggregate, scope: kAudioObjectPropertyScopeOutput) else {
                throw SoundFailure("此设备未提供兼容的双声道格式。请改用内置扬声器或其他立体声输出。")
            }
            let control = gain
            try SoundFailure.check(AudioDeviceCreateIOProcIDWithBlock(&proc, aggregate, nil) { _, data, _, result, _ in
                control.render(data, result)
            }, "创建音频回调")
            guard let proc else { throw SoundFailure("没有可用的音频回调。") }
            // Permission prompts can outlive the originating app or request.
            try Task.checkCancellation()
            guard SoundHardware.number(process.id, kAudioProcessPropertyPID) == UInt32(process.pid),
                  SoundHardware.number(process.id, kAudioProcessPropertyIsRunningOutput) == 1 else {
                throw SoundFailure("连接期间应用停止了播放，请重新播放后再试。")
            }
            try SoundFailure.check(AudioDeviceStart(aggregate, proc), "启动应用混音")
        } catch { stop(); throw error }
    }

    private static func stereo(_ id: AudioObjectID, scope: AudioObjectPropertyScope) -> Bool {
        let streams = SoundHardware.ids(id, kAudioDevicePropertyStreams, scope)
        guard !streams.isEmpty, streams.count <= 2 else { return false }
        var channels: UInt32 = 0
        for stream in streams {
            guard let format = SoundHardware.read(stream, kAudioStreamPropertyVirtualFormat, initial: AudioStreamBasicDescription()),
                  format.mFormatID == kAudioFormatLinearPCM,
                  format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32 else { return false }
            channels += format.mChannelsPerFrame
        }
        return channels == 2
    }

    func stop() {
        if let proc {
            AudioDeviceStop(aggregate, proc)
            AudioDeviceDestroyIOProcID(aggregate, proc)
            self.proc = nil
        }
        if aggregate != 0 { AudioHardwareDestroyAggregateDevice(aggregate); aggregate = 0 }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap); tap = 0 }
    }
    deinit { stop() }
}
