import SwiftUI
import Darwin

struct ModuleSettings: View {
    @State private var features = false

    var body: some View {
        VStack(spacing: 0) {
            Picker(L10n.tr("worker.modules"), selection: $features) {
                Text(L10n.tr("worker.services")).tag(false)
                Text(L10n.tr("worker.features")).tag(true)
            }.toolPagePicker()

            if features { FeatureControls() }
            else { ServiceControls() }
        }
    }
}

private struct FeatureControls: View {
    @ObservedObject var dock = TAIOAppServices.shared.windowManager
    @ObservedObject var tab = TAIOAppServices.shared.iTab
    @ObservedObject var bar = TAIOAppServices.shared.menuBarManager
    @ObservedObject var shortcuts = TAIOAppServices.shared.flyKey
    @ObservedObject var clipboard = TAIOAppServices.shared.clipboard
    @ObservedObject var finder = TAIOAppServices.shared.finderContext
    @ObservedObject var sound = SoundStore.shared

    var body: some View {
        Form {
            Section {
                Toggle(L10n.tr("hover.over.dock.for.previews"), isOn: $dock.dockHoverEnabled)
                Toggle(L10n.tr("enable.itab"), isOn: $tab.enabled)
                Toggle(L10n.tr("maintain.icon.visibility.and.order"), isOn: $bar.monitorEnabled)
                Toggle(L10n.tr("double.tap.for.flykey"), isOn: $shortcuts.isEnabled)
                Toggle(L10n.tr("record.clipboard.history"), isOn: $clipboard.isMonitoring)
                Toggle(L10n.tr("enable.context.menu"), isOn: $finder.enabled)
                Toggle(L10n.tr("automatic.mixing"), isOn: Binding(get: { sound.automatic }, set: sound.setAutomatic))
            } footer: {
                Text(L10n.tr("worker.features.hint")).font(.callout).foregroundStyle(.secondary)
            }
        }.toolForm()
    }
}

private struct ServiceControls: View {
    @ObservedObject var supervisor = WorkerSupervisor.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                VStack(spacing: 0) {
                    ForEach(WorkerRole.allCases) { role in
                        if role != WorkerRole.allCases.first { Divider().padding(.leading, 30) }
                        WorkerRow(role: role, status: supervisor.status[role] ?? .init())
                            .padding(.horizontal, 14).frame(minHeight: 46)
                    }
                }.toolSurface()
                Text(L10n.tr("worker.services.hint"))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(.horizontal, ToolStyle.inset).padding(.bottom, 14)
        }
    }
}

private struct WorkerRow: View {
    let role: WorkerRole
    let status: WorkerSupervisor.Status
    @State private var usage = ""
    @State private var restarting = false

    private var description: String {
        if restarting { return L10n.tr("worker.restarting") }
        if status.paused { return L10n.tr("worker.paused") }
        if let issue = status.issue { return issue }
        guard let pid = status.pid else {
            return status.active > 0 ? L10n.tr("starting") : L10n.tr("worker.dormant")
        }
        let state = status.active > 0 ? L10n.tr("worker.working") : L10n.tr("idle")
        return "\(state) · PID \(pid)" + (usage.isEmpty ? "" : " · " + usage)
    }

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(status.pid == nil ? Color.secondary.opacity(0.4) : Color.green).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 3) {
                Text(role.title).font(.headline)
                Text(description).monospacedDigit().font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if !status.hosted && !restarting {
                if !status.paused {
                    Button(status.active > 0 || status.pid != nil ? L10n.tr("stop") : L10n.tr("pause")) {
                        WorkerSupervisor.shared.stop(role)
                    }
                }
                if status.pid != nil || status.issue != nil {
                    Button(L10n.tr("worker.restart")) {
                        restarting = true
                        Task {
                            await WorkerSupervisor.shared.restart(role)
                            restarting = false
                        }
                    }
                }
            }
        }.padding(.vertical, 3)
        .task(id: status.pid) {
            usage = ""
            guard let pid = status.pid else { return }
            var previous: WorkerSample?
            while !Task.isCancelled, let sample = WorkerSample(pid: pid, role: role) {
                usage = sample.formatted(since: previous)
                previous = sample
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }
}

/// Sample only when a live service is visible on the settings page.
struct WorkerSample {
    let memory: Int64
    let cpu: UInt64
    let time = ProcessInfo.processInfo.systemUptime

    init?(pid: pid_t, role: WorkerRole) {
        guard role.owns(pid) else { return nil }
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { return nil }
        memory = Int64(clamping: info.pti_resident_size)
        cpu = info.pti_total_user + info.pti_total_system
    }

    func formatted(since previous: WorkerSample?) -> String {
        let rss = TAIOFormat.bytes(memory)
        guard let previous, cpu >= previous.cpu, time > previous.time else { return rss }
        var clock = mach_timebase_info_data_t()
        guard mach_timebase_info(&clock) == KERN_SUCCESS, clock.denom != 0 else { return rss }
        let nanos = Double(cpu - previous.cpu) * Double(clock.numer) / Double(clock.denom)
        let percent = nanos / (time - previous.time) / 10_000_000
        return rss + " · CPU " + String(format: "%.1f%%", percent)
    }
}
