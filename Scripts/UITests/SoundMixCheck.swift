import AppKit
import AVFAudio
import CoreAudio

/// Optional hardware check. Only tap two child PIDs emitting PCM silence.
/// Never change the default output, hardware level or system mute state.
@main @MainActor
enum SoundMixCheck {
    static func main() throws {
        if CommandLine.arguments.dropFirst().first == "--silence" {
            try playSilence()
            return
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task {
            do { try await check(); exit(0) }
            catch { print(error.localizedDescription); exit(1) }
        }
        NSApp.run()
    }

    static func playSilence() throws {
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800),
              let channels = buffer.floatChannelData else { throw SoundFailure("Cannot create PCM fixture") }
        engine.connect(player, to: engine.mainMixerNode, format: format)
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<2 { channels[i].initialize(repeating: 0, count: Int(buffer.frameLength)) }
        player.scheduleBuffer(buffer, at: nil, options: .loops)
        try engine.start()
        player.play()
        Thread.sleep(forTimeInterval: 40)
        player.stop()
        engine.stop()
    }

    static func check() async throws {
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
        func launch() throws -> Process {
            let child = Process()
            child.executableURL = executable
            child.arguments = ["--silence"]
            try child.run()
            return child
        }
        func waitFor(_ label: String, _ matches: () -> Bool) async throws {
            for _ in 0..<120 {
                if matches() { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw SoundFailure("Timed out: \(label), \(store.failures)")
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
