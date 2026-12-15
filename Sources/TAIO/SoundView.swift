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
            Toggle("菜单栏独立显示混音", isOn: $showMixer).toggleStyle(.switch).controlSize(.small)
                .onChange(of: showMixer) { _, visible in MixerStatusItem.shared.setVisible(visible) }
            Button("刷新音频设备", systemImage: "arrow.clockwise") { store.refresh() }.help("刷新音频设备")
        }
    }
}

struct QuickSoundButton: View {
    let open: () -> Void
    @State private var presented = false
    var body: some View {
        Button("音量与混音", systemImage: "speaker.wave.2") { presented.toggle() }
            .labelStyle(.iconOnly).buttonStyle(.plain).help("音量与混音")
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
                Label("音量与混音", systemImage: "speaker.wave.2").font(.headline)
                Spacer()
                Button("打开主窗口", systemImage: "arrow.up.right.square", action: open).buttonStyle(.borderless)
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
                    Button("关闭提示", systemImage: "xmark") { store.message = nil }.labelStyle(.iconOnly).buttonStyle(.plain)
                }.foregroundStyle(.secondary)
            }
            group("系统", expanded: $system) {
                ForEach(SoundRole.allCases) { role in
                    let level = store.levels[role] ?? SoundLevel()
                    let shared = role == .alerts && store.defaults[role] != nil && store.defaults[role] == store.defaults[.output]
                    let devices = store.devices.filter { $0.roles.contains(role) }
                    MixerRow {
                        ToolGlyph(symbol: role == .input ? "mic" : role == .alerts ? "bell" : "speaker.wave.2", size: 26)
                        Text(role.rawValue)
                    } level: {
                        if shared {
                            Label("与输出共用音量", systemImage: "link").font(.callout).foregroundStyle(.secondary)
                        } else {
                            LevelControl(name: role.rawValue, level: level, input: role == .input,
                                         adjust: { store.adjust(role, key: SoundHardware.volume, value: $0) },
                                         mute: { store.adjust(role, key: SoundHardware.mute, value: $0 ? 1 : 0) })
                        }
                    } device: {
                        deviceMenu(devices, id: store.defaults[role], label: role.rawValue + "设备") {
                            store.select($0, role: role)
                        }
                    } action: {
                        if !shared, let balance = level.balance {
                            BalanceButton(balance: balance) { store.adjust(role, key: SoundHardware.balance, value: $0) }
                        }
                    }
                    if !shared && role != .input && level.atUnmutedMinimum {
                        HStack(spacing: 8) {
                            Label(level.mute == false ? "已到最低音量，设备未静音，仍可能出声。" :
                                  "已到最低音量，设备未提供静音控制，仍可能出声。", systemImage: "speaker.wave.1")
                                .foregroundStyle(.secondary)
                            Spacer()
                            if level.mute == false {
                                Button("静音" + role.rawValue) { store.adjust(role, key: SoundHardware.mute, value: 1) }
                                    .controlSize(.small)
                            }
                        }.font(.callout).padding(.bottom, 6)
                    }
                }
            }
            group("应用混音", expanded: $apps, showAutomatic: true) {
                if ordered.isEmpty {
                    Label("播放音乐或视频后，应用会出现在这里。", systemImage: "waveform")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 62)
                }
                LazyVStack(spacing: 0) {
                    ForEach(ordered) { entry in
                        MixRow(store: store, entry: entry, pinned: keys.contains(entry.id), pin: pin)
                    }
                }
            }
            Text(store.automatic
                 ? "播放时自动混音。暂停或退出后仍可调节，下次播放沿用这里的设置。"
                 : "自动混音已关闭，当前使用原声。打开「应用混音」开关即可恢复。")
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
                }.buttonStyle(.plain).accessibilityValue(expanded.wrappedValue ? "展开" : "收起")
                if showAutomatic {
                    Toggle("自动混音", isOn: Binding(get: { store.automatic }, set: store.setAutomatic))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small).help("开启或关闭自动混音")
                }
            } level: {
                if expanded.wrappedValue { Text("音量").font(.callout).foregroundStyle(.secondary).padding(.leading, 27) }
            } device: {
                if expanded.wrappedValue { Text("设备").font(.callout).foregroundStyle(.secondary) }
            } action: {
                if showAutomatic && expanded.wrappedValue {
                    Text("混音").font(.callout).foregroundStyle(.secondary)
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
                Button(silent ? "取消静音" : "静音", systemImage: input ? (silent ? "mic.slash" : "mic") :
                       (silent ? "speaker.slash" : "speaker.wave.2")) { mute(!silent) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).frame(width: 21)
                    .foregroundStyle(silent ? Color.red : .primary)
                    .disabled(atZero).help(atZero ? "向右拖动滑杆来取消静音" : (silent ? "取消静音" : "静音"))
            }
            if let volume = level.volume {
                Slider(value: Binding(get: { volume }, set: adjust), in: 0...1).accessibilityLabel(name + "音量")
                Group {
                    if volume > 0 && volume < 0.005 {
                        Text(verbatim: "<1%")
                    } else {
                        Text(volume, format: .percent.precision(.fractionLength(0)))
                    }
                }.monospacedDigit().font(.callout).frame(width: 44, alignment: .trailing)
            } else {
                Text("无法调节音量").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

private struct BalanceButton: View {
    let balance: Float
    let adjust: (Float) -> Void
    @State private var presented = false
    var body: some View {
        Button("平衡") { presented.toggle() }.controlSize(.small)
            .popover(isPresented: $presented) {
                HStack {
                    Text("左")
                    Slider(value: Binding(get: { balance }, set: adjust), in: 0...1).accessibilityLabel("左右平衡")
                    Text("右")
                    Button("居中") { adjust(0.5) }
                }.frame(width: 230).padding()
            }
    }
}

@MainActor private func deviceMenu(_ devices: [SoundDevice], id: AudioDeviceID?, label: String,
                                   select: @escaping (AudioDeviceID) -> Void) -> some View {
    let selected = devices.first { $0.id == id }
    return Menu {
        ForEach(devices) { device in
            Button { select(device.id) } label: {
                if selected == device { Label(device.name, systemImage: "checkmark") }
                else { Text(device.name) }
            }
        }
    } label: {
        Text(selected?.name ?? "设备不可用").lineLimit(1).truncationMode(.middle)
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
            Button(pinned ? "取消置顶" : "同组置顶", systemImage: pinned ? "star.fill" : "star") { pin(key) }
                .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(pinned ? Color.accentColor : .secondary)
                .help(pinned ? "取消置顶" : "在相同播放状态的应用中置顶")
            if let icon {
                Image(nsImage: icon).resizable().frame(width: 24, height: 24)
            } else { ToolGlyph(symbol: "waveform", size: 24) }
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name).lineLimit(1).truncationMode(.tail).help(entry.name)
                if failed {
                    Button("连接失败 · 重试") { store.retry(key) }.buttonStyle(.link).font(.caption)
                        .help(store.playing.first(where: { $0.bundleID == key && store.failures[$0.id] != nil })
                            .flatMap { store.failures[$0.id] } ?? "检查系统音频录制权限并重试")
                } else {
                    Text(entry.status.rawValue).font(.caption).lineLimit(1)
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
                    if setting.outputUID.isEmpty { Label("跟随系统", systemImage: "checkmark") }
                    else { Text("跟随系统") }
                }
                Divider()
                ForEach(outputs) { output in
                    Button { store.update(key, outputUID: output.uid) } label: {
                        if output == selection { Label(output.name, systemImage: "checkmark") }
                        else { Text(output.name) }
                    }
                }
            } label: {
                Text(selection?.name ?? (setting.outputUID.isEmpty ? "跟随系统" : "暂用系统输出"))
                    .lineLimit(1).truncationMode(.middle)
            }.disabled(!enabled).accessibilityLabel(entry.name + "输出设备")
        } action: {
            Toggle(entry.name + "混音", isOn: Binding(get: { enabled }, set: { store.update(key, enabled: $0) }))
                .labelsHidden().toggleStyle(.switch).disabled(!store.automatic)
                .help(enabled ? "恢复原声并保留混音设置" : "自动混音")
        }
        .onAppear {
            if icon == nil, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: key) {
                icon = NSWorkspace.shared.icon(forFile: url.path)
            }
        }
    }
}
