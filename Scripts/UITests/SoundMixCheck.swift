import AppKit
import AVFAudio
import CoreAudio

/// Optional hardware check. Only tap two child PIDs emitting PCM silence.
/// Never change the default output, hardware level or system mute state.
@main @MainActor
enum SoundMixCheck {
    static func main() throws {
        let cues = CommandLine.arguments.contains("--short-cues")
        if CommandLine.arguments.dropFirst().first == "--silence" {
            try playSilence(cues: cues)
            return
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task {
            do { try await check(cues: cues); exit(0) }
            catch { print(error.localizedDescription); exit(1) }
        }
        NSApp.run()
    }

    static func playSilence(cues: Bool) throws {
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800),
              let channels = buffer.floatChannelData else { throw SoundFailure("Cannot create PCM fixture") }
        engine.connect(player, to: engine.mainMixerNode, format: format)
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<2 { channels[i].initialize(repeating: 0, count: Int(buffer.frameLength)) }
        if cues {
            engine.prepare()
            while readLine() != nil {
                player.scheduleBuffer(buffer)
                try engine.start()
                player.play()
                Thread.sleep(forTimeInterval: 0.075)
                player.stop()
                engine.stop()
            }
            return
        }
        player.scheduleBuffer(buffer, at: nil, options: .loops)
        try engine.start()
        player.play()
        Thread.sleep(forTimeInterval: 40)
        player.stop()
        engine.stop()
    }

    static func check(cues: Bool) async throws {
        let suite = "TAIO.SilentMixCheck." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw SoundFailure("Private preferences unavailable") }
        defer { defaults.removePersistentDomain(forName: suite) }
        var children = [Process]()
        let page = UUID()
        // Allowlist only these child PIDs, including after relaunch. The store
        // sees no real players even when automatic mixing is enabled.
        func isolated() -> SoundStore {
            SoundStore(preferences: defaults) { all in
                all.compactMap { source in
                    guard let index = children.firstIndex(where: { $0.isRunning && $0.processIdentifier == source.pid })
                    else { return nil }
                    if cues {
                        return SoundProcess(id: source.id, pid: source.pid, name: "Editor", running: source.running,
                                            bundleID: SoundProcess.applicationKey("test.editor.helper"))
                    }
                    return SoundProcess(id: source.id, pid: source.pid, name: "Fixture \(index)", running: source.running,
                                        bundleID: "test.audio.\(index)")
                }
            }
        }
        let store = isolated()
        defer {
            store.shutdown()
            for child in children where child.isRunning { child.terminate() }
        }
        guard let id = SoundHardware.number(SoundHardware.system, SoundRole.output.selector),
              SoundHardware.ids(id, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).isEmpty,
              let executable = Bundle.main.executableURL else { throw SoundFailure("Use an output-only stereo device") }
        let before = SoundHardware.level(id, role: .output)
        func privateDevices() -> Set<AudioDeviceID> {
            Set(SoundHardware.ids(SoundHardware.system, kAudioHardwarePropertyDevices).filter {
                SoundHardware.string($0, kAudioDevicePropertyDeviceUID)?.hasPrefix("com.darkside.TAIO.mix.") == true
            })
        }
        let existing = privateDevices()
        var inputs = [Pipe]()
        func launch() throws -> Process {
            let child = Process()
            child.executableURL = executable
            child.arguments = ["--silence"]
            if cues {
                let input = Pipe()
                child.standardInput = input
                inputs.append(input)
                child.arguments?.append("--short-cues")
            }
            try child.run()
            return child
        }
        func waitFor(_ label: String, in subject: SoundStore? = nil, _ matches: () -> Bool) async throws {
            for _ in 0..<120 {
                if matches() { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw SoundFailure("Timed out: \(label), \((subject ?? store).failures)")
        }
        if cues {
            let settings = ["test.editor": SavedMix(level: 0)]
            defaults.set(try JSONEncoder().encode(settings), forKey: "TAIO.sound.lastMix.v1")
            let editor = isolated()
            defer { editor.shutdown() }
            editor.activate()
            editor.setAutomatic(true)
            children.append(try launch())
            children.append(try launch())
            try await waitFor("mute both idle helpers before playback", in: editor) {
                editor.mixes.count == 2 && editor.mixes.values.allSatisfy { $0.route == .silence && !$0.process.running }
            }
            let sources = Set(editor.mixes.keys)
            func muteTaps() -> Set<AudioObjectID> {
                Set(SoundHardware.ids(SoundHardware.system, kAudioHardwarePropertyTapList).filter { id in
                    guard let raw = SoundHardware.read(id, kAudioTapPropertyDescription,
                                                       initial: Optional<Unmanaged<CATapDescription>>.none) ?? nil else { return false }
                    let tap = raw.takeRetainedValue()
                    return tap.isPrivate && !tap.isExclusive && tap.muteBehavior == .muted &&
                        tap.processes.count == 1 && sources.contains(tap.processes[0])
                })
            }
            let armed = muteTaps()
            guard armed.count == sources.count else { throw SoundFailure("HAL did not confirm both mute taps") }
            let attached = privateDevices().subtracting(existing)
            let tapUIDs = Set(armed.compactMap { SoundHardware.string($0, kAudioTapPropertyUID) })
            func confirmedMuteDevices() -> Bool {
                // A standalone tap can report .muted while the process remains audible.
                // Require a live sub-tap per helper with no hardware or I/O engine.
                guard attached.count == sources.count, tapUIDs.count == sources.count,
                      privateDevices().subtracting(existing) == attached else { return false }
                var mounted = Set<String>()
                for device in attached {
                    guard SoundHardware.ids(device, kAudioAggregateDevicePropertySubTapList).count == 1,
                          SoundHardware.ids(device, kAudioAggregateDevicePropertyActiveSubDeviceList).isEmpty,
                          SoundHardware.ids(device, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput).isEmpty,
                          SoundHardware.number(device, kAudioDevicePropertyDeviceIsRunning) == 0,
                          let raw = SoundHardware.read(device, kAudioAggregateDevicePropertyTapList,
                                                       initial: Optional<Unmanaged<CFArray>>.none) ?? nil,
                          let ids = raw.takeRetainedValue() as? [String], ids.count == 1 else { return false }
                    mounted.insert(ids[0])
                }
                return mounted == tapUIDs
            }
            guard confirmedMuteDevices() else { throw SoundFailure("Mute taps not attached before playback") }
            for input in inputs {
                try input.fileHandleForWriting.write(contentsOf: Data("cue\n".utf8))
                var observedPlayback = false
                for _ in 0..<12 {
                    try await Task.sleep(for: .milliseconds(25))
                    observedPlayback = observedPlayback || sources.contains {
                        SoundHardware.number($0, kAudioProcessPropertyIsRunningOutput) == 1
                    }
                    guard muteTaps() == armed, confirmedMuteDevices() else { throw SoundFailure("Mute dropped during short cue") }
                }
                guard observedPlayback else { throw SoundFailure("Short cue did not start") }
            }
            try await Task.sleep(for: .milliseconds(2400))
            guard muteTaps() == armed, confirmedMuteDevices(),
                  editor.entries(pinned: []).first?.status == .muted else { throw SoundFailure("Mute lost on idle") }
            editor.update("test.editor", level: 0.6)
            try await waitFor("restore idle helpers", in: editor) {
                editor.mixes.isEmpty && muteTaps().isEmpty && privateDevices() == existing
            }
            editor.update("test.editor", mute: true)
            try await waitFor("explicit mute on idle helpers", in: editor) { muteTaps().count == sources.count }
            editor.setAutomatic(false)
            guard muteTaps().isEmpty, privateDevices() == existing,
                  SoundHardware.number(SoundHardware.system, SoundRole.output.selector) == id,
                  SoundHardware.level(id, role: .output) == before else { throw SoundFailure("Cleanup or hardware changed") }
            print("Short cues passed: two idle helpers, 75 ms cues, stable HAL mutes, unmute and shutdown. Hardware unchanged.")
            return
        }
        store.activate()
        guard !store.automatic else { throw SoundFailure("Unexpected audio capture before opt-in") }
        store.setAutomatic(true)
        children = try [launch(), launch()]
        try await waitFor("background auto start") { store.mixes.count == 2 }
        store.show(page, mixer: true)
        store.update("test.audio.0", level: 0.45)
        store.update("test.audio.1", mute: true)
        store.hide(page)
        try await Task.sleep(for: .milliseconds(4500))
        guard store.mixes.count == 2, Set(store.mixes.values.map(\.gain)) == [0.45, 0] else {
            throw SoundFailure("Unexpected gain or early stop")
        }
        try await waitFor("switch to a private mute tap") {
            store.mixes.values.contains { $0.process.pid == children[1].processIdentifier && $0.route == .silence }
        }
        store.update("test.audio.1", level: 0.32, mute: false)
        try await waitFor("restore playback at the requested level") {
            Set(store.mixes.values.map(\.gain)) == [0.45, 0.32]
        }
        store.update("test.audio.1", mute: true)
        try await waitFor("mute restored") { store.mixes.values.contains { $0.route == .silence } }
        children[0].terminate()
        try await waitFor("exit with cached row") {
            store.mixes.count == 1 && store.entries(pinned: []).last?.status == .paused && store.saved.count == 2
        }
        store.update("test.audio.0", level: 0.37)
        children[0] = try launch()
        try await waitFor("replacement PID") {
            store.mixes.count == 2 && store.mixes.values.contains { $0.process.pid == children[0].processIdentifier && $0.gain == 0.37 }
        }
        store.update("test.audio.0", enabled: false)
        store.refresh()
        guard store.mixes.count == 1, store.saved.count == 2 else { throw SoundFailure("Bypass was not respected") }
        store.shutdown()
        let reopened = isolated()
        defer { reopened.shutdown() }
        reopened.activate()
        try await waitFor("persisted bypass and mute") {
            reopened.mixes.count == 1 && reopened.mixes.values.first?.muted == true
                && reopened.saved["test.audio.0"]?.enabled == false
        }
        reopened.update("test.audio.0", enabled: true)
        try await waitFor("re-enable") { Set(reopened.mixes.values.map(\.gain)) == [0.37, 0] }
        reopened.setAutomatic(false)
        try await Task.sleep(for: .milliseconds(500))
        guard !reopened.observing, reopened.mixes.isEmpty, reopened.saved.count == 2,
              privateDevices() == existing,
              SoundHardware.number(SoundHardware.system, SoundRole.output.selector) == id,
              SoundHardware.level(id, role: .output) == before else { throw SoundFailure("Cleanup or hardware state changed") }
        print("Auto mix passed: two silent children, background, cached exit, offline edits, new PID, bypass, restart and cleanup. Hardware unchanged.")
    }
}
