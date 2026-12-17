import SwiftUI
import CoreAudio

struct SoundView: View {
    @AppStorage(MixerStatusItem.preferenceKey) private var showMixer = true
    @ObservedObject var store: SoundStore = .shared
    var body: some View {
        ScrollView {
            MixerContent(store: store).frame(maxWidth: 800)
                .padding(ToolStyle.inset).frame(maxWidth: .infinity)
        }
        .toolbar {
            Toggle(L10n.tr("separate.menu.bar.mixer"), isOn: $showMixer).toggleStyle(.switch).controlSize(.small)
                .onChange(of: showMixer) { _, visible in MixerStatusItem.shared.setVisible(visible) }
            Button(L10n.tr("refresh.audio.devices"), systemImage: "arrow.clockwise") { store.refresh() }.help(L10n.tr("refresh.audio.devices"))
        }
    }
}

struct QuickSoundButton: View {
    let open: () -> Void
    @State private var presented = false
    @ObservedObject private var status = MixerStatusItem.shared
    var body: some View {
        Button(status.indicator.title, systemImage: status.indicator.symbol) { presented.toggle() }
            .labelStyle(.iconOnly).buttonStyle(.plain).help(status.indicator.title)
            .popover(isPresented: $presented) {
                QuickSoundPanel { presented = false; open() }
            }
    }
}

struct QuickSoundPanel: View {
    let open: () -> Void
    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Label(L10n.tr("volume.mixer"), systemImage: "speaker.wave.2").font(.headline)
                Spacer()
                Button(L10n.tr("open.main.window"), systemImage: "arrow.up.right.square", action: open).buttonStyle(.borderless)
            }
            ScrollView {
                MixerContent(store: .shared)
            }.scrollBounceBehavior(.basedOnSize)
        }
        .padding(14).frame(width: 626, height: 420)
    }
}

private struct MixerContent: View {
    @ObservedObject var store: SoundStore
    @State private var token = UUID()
    @State private var system = true
    @State private var apps = true
    @AppStorage("TAIO.sound.favorites") private var favorites = ""

    private var pinned: Set<String> { Set(favorites.split(separator: "\n").map { SoundProcess.applicationKey(String($0)) }) }
    private func pin(_ key: String) {
        var keys = pinned
        if !keys.insert(key).inserted { keys.remove(key) }
        favorites = keys.sorted().joined(separator: "\n")
    }

    var body: some View {
        let keys = pinned
        let ordered = store.entries(pinned: keys)
        VStack(alignment: .leading, spacing: ToolStyle.spacing) {
            if let message = store.message {
                HStack {
                    Label(message, systemImage: "info.circle").fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L10n.tr("dismiss"), systemImage: "xmark") { store.message = nil }.labelStyle(.iconOnly).buttonStyle(.plain)
                }.foregroundStyle(.secondary)
            }
            group(L10n.tr("system"), expanded: $system) {
                ForEach(SoundRole.allCases) { role in
                    let level = store.levels[role] ?? SoundLevel()
                    let shared = role == .alerts && store.defaults[role] != nil && store.defaults[role] == store.defaults[.output]
                    let devices = store.devices.filter { $0.roles.contains(role) }
                    MixerRow {
                        ToolGlyph(symbol: role == .input ? "mic" : role == .alerts ? "bell" : "speaker.wave.2", size: 26)
                        Text(role.title)
                    } level: {
                        if shared {
                            Label(L10n.tr("shares.output.volume"), systemImage: "link").font(.callout).foregroundStyle(.secondary)
                        } else {
                            LevelControl(name: role.title, level: level, input: role == .input,
                                         adjust: { store.adjust(role, key: SoundHardware.volume, value: $0) },
                                         mute: { store.adjust(role, key: SoundHardware.mute, value: $0 ? 1 : 0) })
                        }
                    } device: {
                        deviceMenu(devices, id: store.defaults[role], resolving: store.resolvingDevices,
                                   label: role.title + " · " + L10n.tr("device")) {
                            store.select($0, role: role)
                        }
                    } action: {
                        if !shared, let balance = level.balance {
                            BalanceButton(balance: balance) { store.adjust(role, key: SoundHardware.balance, value: $0) }
                        }
                    }
                    if !shared && role != .input && level.atUnmutedMinimum {
                        HStack(spacing: 8) {
                            Label(level.mute == false ? L10n.tr("minimum.volume.device.unmuted.sound.may.still.play") :
                                  L10n.tr("minimum.volume.no.mute.control.sound.may.still"), systemImage: "speaker.wave.1")
                                .foregroundStyle(.secondary)
                            Spacer()
                            if level.mute == false {
                                Button(L10n.tr("mute") + " · " + role.title) { store.adjust(role, key: SoundHardware.mute, value: 1) }
                                    .controlSize(.small)
                            }
                        }.font(.callout).padding(.bottom, 6)
                    }
                }
            }
            group(L10n.tr("app.mixer"), expanded: $apps, showAutomatic: true) {
                if ordered.isEmpty {
                    Label(L10n.tr("play.music.or.video.to.see.apps.here"), systemImage: "waveform")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 62)
                }
                LazyVStack(spacing: 0) {
                    ForEach(ordered) { entry in
                        MixRow(store: store, entry: entry, pinned: keys.contains(entry.id), pin: pin)
                    }
                }
            }
            if !store.automatic || !store.failures.isEmpty {
                HStack {
                    Text(L10n.tr("permission.mix.scope")).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L10n.tr("open.settings")) { PermissionCenter.showSettings(for: .systemAudio) }
                }.font(.callout).foregroundStyle(.secondary)
            }
            Text(store.automatic
                 ? L10n.tr("mix.automatically.during.playback.adjust.even.after.pausing")
                 : L10n.tr("playing.original.audio.enable.app.mixer.to.resume"))
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 2)
        }
        .onAppear { store.show(token, mixer: apps) }
        .onChange(of: apps) { _, visible in store.show(token, mixer: visible) }
        .onDisappear { store.hide(token) }
    }

    private func group(_ title: String, expanded: Binding<Bool>, showAutomatic: Bool = false, @ViewBuilder rows: () -> some View) -> some View {
        VStack(spacing: 0) {
            MixerRow {
                Button { expanded.wrappedValue.toggle() } label: {
                    Image(systemName: expanded.wrappedValue ? "chevron.down" : "chevron.right")
                        .font(.caption.bold()).frame(width: 18, height: 20)
                    Text(title).font(.headline)
                        .accessibilityIdentifier(showAutomatic ? "taio.mixer.apps" : "taio.mixer.system")
                }.buttonStyle(.plain).accessibilityValue(expanded.wrappedValue ? L10n.tr("expand") : L10n.tr("collapse"))
                if showAutomatic {
                    Toggle(L10n.tr("automatic.mixing"), isOn: Binding(get: { store.automatic }, set: store.setAutomatic))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small).help(L10n.tr("toggle.automatic.mixing"))
                }
            } level: {
                if expanded.wrappedValue { Text(L10n.tr("volume")).font(.callout).foregroundStyle(.secondary).padding(.leading, 27) }
            } device: {
                if expanded.wrappedValue { Text(L10n.tr("device")).font(.callout).foregroundStyle(.secondary) }
            } action: {
                if showAutomatic && expanded.wrappedValue {
                    Text(L10n.tr("mixer")).font(.callout).foregroundStyle(.secondary)
                }
            }
            if expanded.wrappedValue {
                Divider()
                rows()
            }
        }.padding(.horizontal, 12).padding(.vertical, 3).toolSurface()
    }
}

private struct MixerRow<Name: View, Level: View, Device: View, Action: View>: View {
    @ViewBuilder let name: Name
    @ViewBuilder let level: Level
    @ViewBuilder let device: Device
    @ViewBuilder let action: Action
    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) { name }.frame(width: 154, alignment: .leading)
            HStack { level }.frame(minWidth: 158, maxWidth: .infinity, alignment: .leading)
            HStack { device }.frame(minWidth: 144, maxWidth: .infinity, alignment: .leading)
            HStack { action }.controlSize(.small).frame(width: 52, alignment: .trailing)
        }.frame(minHeight: 40)
    }
}

private struct LevelControl: View {
    let name: String
    let level: SoundLevel
    var input = false
    let adjust: (Float) -> Void
    let mute: (Bool) -> Void
    var body: some View {
        let silent = level.mute == true
        let atZero = !input && silent && level.volume == 0
        HStack(spacing: 6) {
            if level.mute != nil {
                Button(silent ? L10n.tr("unmute") : L10n.tr("mute"), systemImage: input ? (silent ? "mic.slash" : "mic") :
                       (silent ? "speaker.slash" : "speaker.wave.2")) { mute(!silent) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).frame(width: 21)
                    .foregroundStyle(silent ? Color.red : .primary)
                    .disabled(atZero).help(atZero ? L10n.tr("drag.right.to.unmute") : (silent ? L10n.tr("unmute") : L10n.tr("mute")))
            }
            if let volume = level.volume {
                Slider(value: Binding(get: { volume }, set: adjust), in: 0...1).accessibilityLabel(name + " · " + L10n.tr("volume"))
                Group {
                    if volume > 0 && volume < 0.005 {
                        Text(verbatim: "<1%")
                    } else {
                        Text(volume, format: .percent.precision(.fractionLength(0)))
                    }
                }.monospacedDigit().font(.callout).frame(width: 44, alignment: .trailing)
            } else {
                Text(L10n.tr("volume.unavailable")).font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

private struct BalanceButton: View {
    let balance: Float
    let adjust: (Float) -> Void
    @State private var presented = false
    var body: some View {
        Button(L10n.tr("balanced")) { presented.toggle() }.controlSize(.small)
            .popover(isPresented: $presented) {
                HStack {
                    Text(L10n.tr("balance.left"))
                    Slider(value: Binding(get: { balance }, set: adjust), in: 0...1).accessibilityLabel(L10n.tr("balance"))
                    Text(L10n.tr("balance.right"))
                    Button(L10n.tr("center")) { adjust(0.5) }
                }.frame(width: 230).padding()
            }
    }
}

@MainActor private func deviceMenu(_ devices: [SoundDevice], id: AudioDeviceID?, resolving: Bool, label: String,
                                   select: @escaping (SoundDevice) -> Void) -> some View {
    let selected = devices.first { $0.id == id }
    return Menu {
        ForEach(devices) { device in
            Button { select(device) } label: {
                if selected == device { Label(device.name, systemImage: "checkmark") }
                else { Text(device.name) }
            }
        }
    } label: {
        Text(selected?.name ?? (resolving ? L10n.tr("connecting") : L10n.tr("device.unavailable")))
            .lineLimit(1).truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
    }.disabled(devices.isEmpty).accessibilityLabel(label).help(selected?.name ?? label)
}

private struct MixRow: View {
    @ObservedObject var store: SoundStore
    let entry: MixerEntry
    let pinned: Bool
    let pin: (String) -> Void
    @State private var icon: NSImage?

    var body: some View {
        let key = entry.id
        let setting = entry.setting
        let outputs = store.devices.filter { $0.roles.contains(.output) }
        let selection = outputs.first { $0.uid == setting.outputUID }
        let enabled = setting.enabled && store.automatic
        let failed = entry.status == .failed
        MixerRow {
            Button(pinned ? L10n.tr("unpin") : L10n.tr("pin.within.group"), systemImage: pinned ? "star.fill" : "star") { pin(key) }
                .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(pinned ? Color.accentColor : .secondary)
                .help(pinned ? L10n.tr("unpin") : L10n.tr("pin.above.apps.with.the.same.playback.status"))
            if let icon {
                Image(nsImage: icon).resizable().frame(width: 24, height: 24)
            } else { ToolGlyph(symbol: "waveform", size: 24) }
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name).lineLimit(1).truncationMode(.tail).help(entry.name)
                if failed {
                    Button(L10n.tr("failed.retry")) { store.retry(key) }.buttonStyle(.link).font(.caption)
                        .help(store.targets.first(where: { $0.bundleID == key && store.failures[$0.id] != nil })
                            .flatMap { store.failures[$0.id] } ?? L10n.tr("check.system.audio.recording.access.and.retry"))
                } else {
                    Text(entry.status.title).font(.caption).lineLimit(1)
                        .foregroundStyle(entry.status == .signal ? Color.accentColor : .secondary)
                }
            }
        } level: {
            LevelControl(name: entry.name, level: SoundLevel(volume: setting.level, mute: setting.muted || setting.level == 0),
                         adjust: { store.update(key, level: $0, mute: false) },
                         mute: { store.update(key, mute: $0) })
                .disabled(!enabled)
        } device: {
            Menu {
                Button {
                    store.update(key, outputUID: "")
                } label: {
                    if setting.outputUID.isEmpty { Label(L10n.tr("follow.system"), systemImage: "checkmark") }
                    else { Text(L10n.tr("follow.system")) }
                }
                Divider()
                ForEach(outputs) { output in
                    Button { store.update(key, outputUID: output.uid) } label: {
                        if output == selection { Label(output.name, systemImage: "checkmark") }
                        else { Text(output.name) }
                    }
                }
            } label: {
                Text(selection?.name ?? (setting.outputUID.isEmpty ? L10n.tr("follow.system") : L10n.tr("using.system.output")))
                    .lineLimit(1).truncationMode(.middle)
            }.disabled(!enabled).accessibilityLabel(entry.name + " · " + L10n.tr("output.device"))
        } action: {
            Toggle(entry.name + " · " + L10n.tr("mixer"), isOn: Binding(get: { enabled }, set: { store.update(key, enabled: $0) }))
                .labelsHidden().toggleStyle(.switch).disabled(!store.automatic)
                .help(enabled ? L10n.tr("restore.original.audio.and.keep.settings") : L10n.tr("automatic.mixing"))
        }
        .onAppear {
            if icon == nil, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: key) {
                icon = NSWorkspace.shared.icon(forFile: url.path)
            }
        }
    }
}
