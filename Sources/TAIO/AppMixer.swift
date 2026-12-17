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

/// Core Audio registers the muter when a private aggregate attaches the tap.
/// A silent route needs no physical subdevice, I/O callback or running stream.
final class AppMixerSession {
    let process: SoundProcess
    let route: MixerRoute
    let gain = MixerGain()
    private var tap = AudioObjectID(0)
    private var aggregate = AudioObjectID(0)
    private var proc: AudioDeviceIOProcID?

    init(process: SoundProcess, route: MixerRoute) {
        self.process = process
        self.route = route
    }

    func tapDescription() -> CATapDescription {
        let desc = CATapDescription(stereoMixdownOfProcesses: [process.id])
        desc.name = AppIdentity.name + " · " + process.name
        desc.isPrivate = true
        desc.muteBehavior = route == .silence ? .muted : .mutedWhenTapped
        return desc
    }

    func aggregateDescription(for tap: CATapDescription) -> [String: Any] {
        var subTap: [String: Any] = [kAudioSubTapUIDKey: tap.uuid.uuidString]
        var spec: [String: Any] = [
            kAudioAggregateDeviceUIDKey: "com.darkside.TAIO.mix." + UUID().uuidString,
            kAudioAggregateDeviceNameKey: tap.name,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false
        ]
        if case .playback(let output) = route {
            spec[kAudioAggregateDeviceMainSubDeviceKey] = output.uid
            let device: [String: Any] = [kAudioSubDeviceUIDKey: output.uid, kAudioSubDeviceInputChannelsKey: 0]
            spec[kAudioAggregateDeviceSubDeviceListKey] = [device]
            subTap[kAudioSubTapDriftCompensationKey] = true
        }
        spec[kAudioAggregateDeviceTapListKey] = [subTap]
        return spec
    }

    private var validSource: Bool {
        guard process.id != kAudioObjectUnknown, process.pid > 0,
              process.pid != ProcessInfo.processInfo.processIdentifier,
              SoundHardware.number(process.id, kAudioProcessPropertyPID) == UInt32(process.pid) else { return false }
        if case .playback(let output) = route {
            return SoundHardware.number(process.id, kAudioProcessPropertyIsRunningOutput) == 1 &&
                SoundHardware.string(output.id, kAudioDevicePropertyDeviceUID) == output.uid
        }
        return true
    }

    func start() throws {
        guard tap == 0, validSource else {
            throw SoundFailure(L10n.tr("playback.stopped.or.the.device.disconnected.refresh.to"))
        }
        let desc = tapDescription()
        do {
            try SoundFailure.check(AudioHardwareCreateProcessTap(desc, &tap), L10n.tr("connect.app.audio.check.system.audio.recording.permission"))
            try Task.checkCancellation()
            guard tap != kAudioObjectUnknown, validSource else {
                throw SoundFailure(L10n.tr("playback.stopped.while.connecting.resume.playback.and.retry"))
            }
            let spec = aggregateDescription(for: desc)
            try SoundFailure.check(AudioHardwareCreateAggregateDevice(spec as CFDictionary, &aggregate), L10n.tr("create.mixer.device"))
            try Task.checkCancellation()
            guard aggregate != kAudioObjectUnknown, validSource,
                  SoundHardware.ids(aggregate, kAudioAggregateDevicePropertySubTapList).count == 1 else {
                throw SoundFailure(L10n.tr("playback.stopped.while.connecting.resume.playback.and.retry"))
            }
            if route == .silence {
                guard let value = SoundHardware.read(tap, kAudioTapPropertyDescription,
                                                     initial: Optional<Unmanaged<CATapDescription>>.none) ?? nil else {
                    throw SoundFailure(L10n.tr("connect.app.audio.check.system.audio.recording.permission"))
                }
                let active = value.takeRetainedValue()
                guard active.isPrivate, !active.isExclusive, active.processes == [process.id],
                      active.muteBehavior == .muted else {
                    throw SoundFailure(L10n.tr("no.compatible.audio.check.recording.access.and.output"))
                }
                return
            }
            guard Self.stereo(aggregate, scope: kAudioObjectPropertyScopeInput),
                  Self.stereo(aggregate, scope: kAudioObjectPropertyScopeOutput) else {
                throw SoundFailure(L10n.tr("no.compatible.stereo.format.try.built.in.speakers"))
            }
            let control = gain
            try SoundFailure.check(AudioDeviceCreateIOProcIDWithBlock(&proc, aggregate, nil) { _, data, _, result, _ in
                control.render(data, result)
            }, L10n.tr("create.audio.callback"))
            guard let proc else { throw SoundFailure(L10n.tr("no.audio.callback.available")) }
            // Permission prompts can outlive the originating app or request.
            try Task.checkCancellation()
            guard validSource else {
                throw SoundFailure(L10n.tr("playback.stopped.while.connecting.resume.playback.and.retry"))
            }
            try SoundFailure.check(AudioDeviceStart(aggregate, proc), L10n.tr("start.app.mixer"))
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
