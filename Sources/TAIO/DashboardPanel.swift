import SwiftUI

struct DashboardPanel<Metrics: View>: View {
    @Binding var displayMode: TAIMenuBarDisplayMode
    let recording: Bool
    let startedAt: Date?
    let busy: Bool
    let recent: [ClipboardItem]
    @Binding var monitoring: Bool
    let open: (AppSection?) -> Void
    let screenshot: () -> Void
    let record: () -> Void
    let showIcons: () -> Void
    let copy: (ClipboardItem) -> Bool
    var availableHeight: CGFloat = max(200, (NSScreen.main?.visibleFrame.height ?? 800) - 36)
    @ViewBuilder let metrics: Metrics

    var body: some View {
        ViewThatFits(in: .vertical) {
            content.fixedSize(horizontal: false, vertical: true)
            ScrollView { content }.frame(height: availableHeight)
        }
        .frame(width: 368)
        .frame(maxHeight: availableHeight)
        .fixedSize(horizontal: true, vertical: true)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.85))
    }

    private var content: some View {
        VStack(spacing: 14) {
            HStack(spacing: 9) {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: 7))
                Text("TAIO").font(.system(size: 16, weight: .bold))
                Spacer()
                QuickSoundButton { open(.sound) }
                Button { open(nil) } label: {
                    HStack(spacing: 4) {
                        Text("打开主窗口")
                        Image(systemName: "arrow.up.right").font(.caption.weight(.semibold))
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                Menu {
                    Picker("菜单栏显示", selection: $displayMode) {
                        ForEach(TAIMenuBarDisplayMode.allCases) { Text($0.title).tag($0) }
                    }.pickerStyle(.menu)
                    Button("系统监测") { open(.system) }
                    Button("iBar 菜单栏") { open(.menuBar) }
                    SettingsLink { Text("设置…") }
                    Divider()
                    Button("退出 TAIO") { NSApp.terminate(nil) }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 17)).frame(width: 22, height: 24)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("显示选项与设置")
            }
            HStack(spacing: 8) {
                PanelTile("截图", "camera.viewfinder", prominent: true, action: screenshot)
                    .disabled(busy || recording)
                PanelTile(recording ? "停止录屏" : "录屏", recording ? "stop.circle.fill" : "record.circle",
                          prominent: true, active: recording, action: record)
                    .disabled(busy)
                PanelTile("隐藏图标", "menubar.rectangle", prominent: true, action: showIcons)
            }
            if recording, let startedAt {
                HStack {
                    Label("正在录屏", systemImage: "record.circle.fill").foregroundStyle(.red)
                    Text(startedAt, style: .timer).monospacedDigit()
                }.font(.callout)
            }
            metrics
            DashboardTools()
            Divider()
            RecentClipboard(items: recent, monitoring: $monitoring, open: { open(.clipboard) }, copy: copy)
        }
        .padding(16)
    }
}

private struct DashboardTools: View {
    @ObservedObject private var actions = SystemActionsController.shared
    @ObservedObject private var clamshell = ClamshellSleepController.shared
    @State private var confirmEmptyTrash = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 9) {
            HStack {
                Text("快捷操作").font(.headline)
                Spacer()
                Menu("更多") {
                    Button("屏幕保护", systemImage: "play.display", action: actions.startScreenSaver)
                    Button("关闭屏幕", systemImage: "display", action: actions.sleepDisplay)
                    Button("清洁屏幕", systemImage: "sparkles", action: actions.cleanScreen)
                    Button("清洁键盘", systemImage: "keyboard", action: actions.cleanKeyboard)
                    Divider()
                    Button("切换桌面文件显示", systemImage: "eye.slash", action: actions.toggleDesktopFiles)
                    Button("Dock 自动隐藏", systemImage: "dock.rectangle", action: actions.toggleDockAutoHide)
                    Button("菜单栏自动隐藏", systemImage: "menubar.arrow.up.rectangle", action: actions.toggleMenuBarAutoHide)
                    Divider()
                    Button("电池与节能", systemImage: "battery.75percent", action: actions.openBatterySettings)
                    Button("显示器设置", systemImage: "display.2", action: actions.openDisplaySettings)
                    Divider()
                    Button("清倒废纸篓…", systemImage: "trash") { confirmEmptyTrash = true }
                }
                .menuStyle(.borderlessButton).fixedSize()
            }
            HStack(spacing: 6) {
                PanelTile("保持唤醒", "cup.and.saucer", active: actions.isKeepingAwake, action: actions.toggleKeepAwake)
                PanelTile("合盖不休眠", "laptopcomputer", active: clamshell.isEnabled, action: clamshell.toggle)
                    .disabled(clamshell.isBusy).help(clamshell.status)
                PanelTile("深色模式", "circle.lefthalf.filled", active: scheme == .dark, action: actions.toggleSystemAppearance)
                PanelTile("锁定屏幕", "lock.display", action: actions.lockScreen)
            }
            if clamshell.isBusy || clamshell.isEnabled {
                Text(clamshell.status).font(.callout).foregroundStyle(.secondary)
            }
            if let error = clamshell.errorMessage ?? actions.errorMessage {
                Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled)
            }
        }
        .alert("清倒废纸篓？", isPresented: $confirmEmptyTrash) {
            Button("取消", role: .cancel) {}
            Button("清倒", role: .destructive, action: actions.emptyTrash)
        } message: { Text("废纸篓中的项目将被永久删除。") }
    }
}

private struct PanelTile: View {
    let title: String
    let symbol: String
    let prominent: Bool
    let active: Bool
    let action: () -> Void

    init(_ title: String, _ symbol: String, prominent: Bool = false, active: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.prominent = prominent
        self.active = active
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            let icon = Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                .frame(height: 21)
            if prominent {
                HStack(spacing: 6) {
                    icon.foregroundStyle(active ? Color.red : Color.accentColor)
                    Text(title).font(.body.weight(.medium))
                }
                .frame(maxWidth: .infinity, minHeight: 44)
            } else {
                VStack(spacing: 5) {
                    icon
                    Text(title).font(.callout).lineLimit(1)
                }
                .foregroundStyle(active ? Color(nsColor: .controlAccentColor) : .primary)
                .frame(maxWidth: .infinity, minHeight: 60)
            }
        }
        .buttonStyle(PanelButtonStyle(selected: active && !prominent))
        .accessibilityValue(active ? "已开启" : "")
    }
}

private struct PanelButtonStyle: ButtonStyle {
    var selected = false
    var row = false
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: row ? 6 : 10, style: .continuous)
        configuration.label
            .background(selected ? Color.accentColor.opacity(0.13) : row ? Color.clear : Color(nsColor: .controlBackgroundColor).opacity(0.78), in: shape)
            .overlay { shape.fill(Color.primary.opacity(configuration.isPressed ? 0.12 : hovered ? 0.06 : 0)).allowsHitTesting(false) }
            .overlay { shape.strokeBorder(selected ? Color.accentColor.opacity(0.38) : Color.primary.opacity(row ? 0 : 0.07)) }
            .contentShape(shape)
            .onHover { hovered = $0 }
    }
}

struct DashboardMetrics: View {
    let snapshot: SystemMetricsSnapshot
    let uptime: TimeInterval
    @State private var expanded = false

    var body: some View {
        Button {
            expanded.toggle()
        } label: {
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    meter("CPU", snapshot.cpuUsage)
                    meter("内存", snapshot.memoryUsage)
                    Divider().frame(height: 30)
                    VStack(alignment: .leading, spacing: 3) {
                        rate("下载", "arrow.down", snapshot.downloadRate)
                        rate("上传", "arrow.up", snapshot.uploadRate)
                    }.frame(width: 98, alignment: .leading)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                if expanded {
                    Divider()
                    HStack {
                        Text("读取 \(TAIOFormat.speed(snapshot.diskReadRate))")
                        Spacer()
                        Text("写入 \(TAIOFormat.speed(snapshot.diskWriteRate))")
                    }
                    HStack {
                        Text(snapshot.localIPAddress)
                        Spacer()
                        Text(TAIOFormat.uptime(uptime))
                    }.foregroundStyle(.secondary)
                }
            }
            .font(.callout.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.8)
            .padding(12).contentShape(Rectangle())
        }
        .buttonStyle(PanelButtonStyle())
        .help(expanded ? "收起详细信息" : "显示磁盘读写、IP 和运行时间")
    }

    private func rate(_ label: String, _ icon: String, _ rate: Int64) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(rate == 0 ? "0 KB/s" : TAIOFormat.speed(rate))
        }.accessibilityElement(children: .combine).accessibilityLabel("\(label) \(TAIOFormat.speed(rate))")
    }

    private func meter(_ name: String, _ value: Double) -> some View {
        VStack(spacing: 7) {
            HStack(spacing: 3) {
                Text(name).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(TAIOFormat.percent(value)).fontWeight(.semibold)
            }
            Capsule().fill(.quaternary).frame(height: 4)
                .overlay(alignment: .leading) {
                    GeometryReader { proxy in
                        Capsule().fill(Color.accentColor).frame(width: proxy.size.width * min(1, max(0, value)))
                    }
                }
        }.frame(maxWidth: .infinity)
    }
}

private struct RecentClipboard: View {
    let items: [ClipboardItem]
    @Binding var monitoring: Bool
    let open: () -> Void
    let copy: (ClipboardItem) -> Bool
    @State private var feedback: String?

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Text("最近剪贴板").font(.headline)
                if let feedback { Text(feedback).foregroundStyle(.secondary).font(.callout) }
                Spacer()
                Button { monitoring.toggle() } label: {
                    Image(systemName: monitoring ? "pause.circle" : "play.circle").font(.system(size: 15))
                }
                .accessibilityLabel(monitoring ? "暂停记录" : "继续记录")
                .help(monitoring ? "暂停记录" : "继续记录")
                Button(action: open) {
                    HStack(spacing: 3) {
                        Text("全部")
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    }
                }
            }.buttonStyle(.plain).padding(.bottom, 3)
            if items.isEmpty {
                Text(monitoring ? "暂无记录" : "已暂停记录").foregroundStyle(.secondary).padding(.vertical, 8)
            }
            ForEach(items) { item in
                Button {
                    feedback = copy(item) ? "已复制" : "复制失败"
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: item.kind.symbol).foregroundStyle(.secondary).frame(width: 16)
                        Text(item.panelTitle).lineLimit(1).truncationMode(item.kind == .files ? .middle : .tail)
                        Spacer(minLength: 4)
                        Text(item.createdAt, format: .dateTime.hour().minute()).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .frame(height: 28).padding(.horizontal, 5)
                }
                .buttonStyle(PanelButtonStyle(row: true)).help("复制到剪贴板")
            }
        }
        .task(id: feedback) {
            guard feedback != nil else { return }
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            feedback = nil
        }
    }
}

extension ClipboardItem {
    var panelTitle: String {
        switch kind {
        case .text:
            let preview = (text ?? "").prefix(120).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return preview.isEmpty ? "空文本" : preview
        case .files:
            guard let paths = filePaths, let first = paths.first else { return "文件" }
            let name = URL(fileURLWithPath: first).lastPathComponent
            return paths.count > 1 ? "\(name) 等 \(paths.count) 项" : name
        case .image: return "图片"
        }
    }
}
