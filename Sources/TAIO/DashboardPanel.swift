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
                Text(AppIdentity.name).font(.system(size: 16, weight: .bold))
                Spacer()
                QuickSoundButton { open(.sound) }
                Button { open(nil) } label: {
                    HStack(spacing: 4) {
                        Text(L10n.tr("open.main.window"))
                        Image(systemName: "arrow.up.right").font(.caption.weight(.semibold))
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                Menu {
                    Picker(L10n.tr("menu.bar.display"), selection: $displayMode) {
                        ForEach(TAIMenuBarDisplayMode.allCases) { Text($0.title).tag($0) }
                    }.pickerStyle(.menu)
                    Button(L10n.tr("system.monitor")) { open(.system) }
                    Button(L10n.tr("ibar.menu.bar")) { open(.menuBar) }
                    SettingsLink { Text(L10n.tr("settings.dashboardpanel")) }
                    Divider()
                    Button(L10n.tr("quit.taio")) { NSApp.terminate(nil) }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 17)).frame(width: 22, height: 24)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(L10n.tr("display.and.settings"))
            }
            HStack(spacing: 8) {
                PanelTile(L10n.tr("screenshot"), "camera.viewfinder", prominent: true, action: screenshot)
                    .disabled(busy || recording)
                PanelTile(recording ? L10n.tr("stop.recording") : L10n.tr("record"), recording ? "stop.circle.fill" : "record.circle",
                          prominent: true, active: recording, action: record)
                    .disabled(busy)
                PanelTile(L10n.tr("hidden.icons"), "menubar.rectangle", prominent: true, action: showIcons)
            }
            if recording, let startedAt {
                HStack {
                    Label(L10n.tr("recording"), systemImage: "record.circle.fill").foregroundStyle(.red)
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
                Text(L10n.tr("quick.actions")).font(.headline)
                Spacer()
                Menu(L10n.tr("more")) {
                    Button(L10n.tr("screen.saver"), systemImage: "play.display", action: actions.startScreenSaver)
                    Button(L10n.tr("display.off"), systemImage: "display", action: actions.sleepDisplay)
                    Button(L10n.tr("clean.screen"), systemImage: "sparkles", action: actions.cleanScreen)
                    Button(L10n.tr("clean.keyboard"), systemImage: "keyboard", action: actions.cleanKeyboard)
                    Divider()
                    Button(L10n.tr("toggle.desktop.files"), systemImage: "eye.slash", action: actions.toggleDesktopFiles)
                    Button(L10n.tr("auto.hide.dock"), systemImage: "dock.rectangle", action: actions.toggleDockAutoHide)
                    Button(L10n.tr("auto.hide.menu"), systemImage: "menubar.arrow.up.rectangle", action: actions.toggleMenuBarAutoHide)
                    Divider()
                    Button(L10n.tr("battery.power"), systemImage: "battery.75percent", action: actions.openBatterySettings)
                    Button(L10n.tr("displays"), systemImage: "display.2", action: actions.openDisplaySettings)
                    Divider()
                    Button(L10n.tr("empty.trash"), systemImage: "trash") { confirmEmptyTrash = true }
                }
                .menuStyle(.borderlessButton).fixedSize()
            }
            HStack(spacing: 6) {
                PanelTile(L10n.tr("keep.awake"), "cup.and.saucer", active: actions.isKeepingAwake, action: actions.toggleKeepAwake)
                PanelTile(L10n.tr("power.closed.lid.short"), "laptopcomputer", active: clamshell.isEnabled, action: clamshell.toggle)
                    .disabled(clamshell.isBusy).help(clamshell.status)
                PanelTile(L10n.tr("dark.mode"), "circle.lefthalf.filled", active: scheme == .dark, action: actions.toggleSystemAppearance)
                PanelTile(L10n.tr("lock.screen"), "lock.display", action: actions.lockScreen)
            }
            if clamshell.isBusy || clamshell.isEnabled {
                Text(clamshell.status).font(.callout).foregroundStyle(.secondary)
            }
            if let error = clamshell.errorMessage ?? actions.errorMessage {
                Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled)
                if clamshell.errorMessage == nil, let issue = actions.permissionIssue {
                    Button(PermissionCenter.descriptor(for: issue).title) { PermissionCenter.showSettings(for: issue) }
                }
            }
        }
        .alert(L10n.tr("empty.trash.dashboardpanel"), isPresented: $confirmEmptyTrash) {
            Button(L10n.tr("cancel"), role: .cancel) {}
            Button(L10n.tr("empty"), role: .destructive, action: actions.emptyTrash)
        } message: { Text(L10n.tr("items.in.the.trash.will.be.permanently.deleted")) }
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
                    Text(title).font(.callout).multilineTextAlignment(.center)
                        .lineLimit(2).minimumScaleFactor(0.88)
                }
                .foregroundStyle(active ? Color(nsColor: .controlAccentColor) : .primary)
                .frame(maxWidth: .infinity, minHeight: 60)
            }
        }
        .buttonStyle(PanelButtonStyle(selected: active && !prominent))
        .accessibilityValue(active ? L10n.tr("on") : "")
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
                    meter(L10n.tr("memory"), snapshot.memoryUsage)
                    Divider().frame(height: 30)
                    VStack(alignment: .leading, spacing: 3) {
                        rate(L10n.tr("download"), "arrow.down", snapshot.downloadRate)
                        rate(L10n.tr("upload"), "arrow.up", snapshot.uploadRate)
                    }.frame(width: 98, alignment: .leading)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                if snapshot.temperatures != TemperatureReadings() {
                    HStack(spacing: 12) {
                        temperature("CPU", snapshot.temperatures.cpu)
                        temperature("GPU", snapshot.temperatures.gpu)
                        if snapshot.temperatures.battery != nil {
                            temperature(L10n.tr("battery"), snapshot.temperatures.battery)
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .help(L10n.tr("monitor.temperature.peak"))
                }
                if expanded {
                    Divider()
                    HStack {
                        Text(L10n.tr("read", "\(TAIOFormat.speed(snapshot.diskReadRate))"))
                        Spacer()
                        Text(L10n.tr("write", "\(TAIOFormat.speed(snapshot.diskWriteRate))"))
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
        .help(expanded ? L10n.tr("hide.details") : L10n.tr("show.disk.i.o.ip.and.uptime"))
    }

    private func temperature(_ name: String, _ degrees: Double?) -> some View {
        HStack(spacing: 4) {
            Text(name).foregroundStyle(.secondary)
            Text(TAIOFormat.temperature(degrees)).fontWeight(.semibold)
        }.frame(maxWidth: .infinity, alignment: .leading)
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
                Text(L10n.tr("recent.clipboard")).font(.headline)
                if let feedback { Text(feedback).foregroundStyle(.secondary).font(.callout) }
                Spacer()
                Button { monitoring.toggle() } label: {
                    Image(systemName: monitoring ? "pause.circle" : "play.circle").font(.system(size: 15))
                }
                .accessibilityLabel(monitoring ? L10n.tr("pause.history") : L10n.tr("resume.history"))
                .help(monitoring ? L10n.tr("pause.history") : L10n.tr("resume.history"))
                Button(action: open) {
                    HStack(spacing: 3) {
                        Text(L10n.tr("all"))
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    }
                }
            }.buttonStyle(.plain).padding(.bottom, 3)
            if items.isEmpty {
                Text(monitoring ? L10n.tr("no.history") : L10n.tr("history.paused.dashboardpanel")).foregroundStyle(.secondary).padding(.vertical, 8)
            }
            ForEach(items) { item in
                Button {
                    feedback = copy(item) ? L10n.tr("copied") : L10n.tr("copy.failed")
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: item.kind.symbol).foregroundStyle(.secondary).frame(width: 16)
                        Text(item.panelTitle).lineLimit(1).truncationMode(item.kind == .files ? .middle : .tail)
                        Spacer(minLength: 4)
                        Text(item.createdAt, format: .dateTime.hour().minute()).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .frame(height: 28).padding(.horizontal, 5)
                }
                .buttonStyle(PanelButtonStyle(row: true)).help(L10n.tr("copy.to.clipboard"))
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
            return preview.isEmpty ? L10n.tr("empty.text") : preview
        case .files:
            guard let paths = filePaths, let first = paths.first else { return L10n.tr("files") }
            let name = URL(fileURLWithPath: first).lastPathComponent
            return paths.count > 1 ? L10n.tr("and.others.total", "\(name)", "\(paths.count)") : name
        case .image: return L10n.tr("images")
        }
    }
}
