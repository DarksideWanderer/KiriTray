import SwiftUI
import Charts

struct AppOffView: View {
    @EnvironmentObject private var store: AppOffStore
    @EnvironmentObject private var permissions: PermissionCenter
    @State private var selection: ManagedApplication.ID?
    @State private var editingApplication: ManagedApplication?
    @State private var showHistory = false
    @State private var showMemoryHistory = false
    @State private var showAutomationSettings = false
    @State private var searchText = ""
    @State private var includeIgnored = false

    var body: some View {
        VStack(spacing: 0) {
            PermissionInlineBanner(
                permission: .screenRecording,
                title: L10n.tr("screen.recording.access.required.to.count.windows"),
                detail: L10n.tr("without.access.taio.still.shows.apps.and.memory")
            )

            Table(filteredApplications, selection: $selection) {
                TableColumn(L10n.tr("apps")) { app in
                    HStack(spacing: 9) {
                        if let url = app.bundleURL {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 28, height: 28)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.name)
                                .foregroundStyle(store.isIgnored(app.bundleIdentifier) ? .secondary : .primary)
                            Text(app.bundleIdentifier).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .width(min: 220, ideal: 280)
                TableColumn(L10n.tr("status")) { app in
                    Label(app.isActive ? L10n.tr("in.use") : backgroundText(app), systemImage: app.isActive ? "circle.fill" : "clock")
                        .foregroundStyle(app.isActive ? .green : .secondary)
                }
                .width(min: 120, ideal: 160)
                TableColumn(L10n.tr("windows")) { app in Text("\(app.visibleWindowCount)").monospacedDigit() }
                    .width(55)
                TableColumn(L10n.tr("memory")) { app in
                    Text(TAIOFormat.bytes(Int64(app.memoryBytes))).monospacedDigit()
                }
                .width(90)
                TableColumn(L10n.tr("rules")) { app in
                    Text(store.rule(for: app.bundleIdentifier).isEnabled ? L10n.tr("enabled") : L10n.tr("off"))
                        .foregroundStyle(store.rule(for: app.bundleIdentifier).isEnabled ? .blue : .secondary)
                }
                .width(70)
            }
            .alternatingRowBackgrounds(.disabled)
            .scrollContentBackground(.hidden)
            .overlay {
                if filteredApplications.isEmpty {
                    ToolEmptyState(title: searchText.isEmpty ? L10n.tr("no.apps.to.manage") : L10n.tr("no.matching.apps"),
                                   symbol: "bolt.badge.clock",
                                   message: searchText.isEmpty ? L10n.tr("open.an.app.to.set.up.automatic.quit") : L10n.tr("try.an.app.name.or.another.keyword")) {
                        if !searchText.isEmpty { Button(L10n.tr("clear.search")) { searchText = "" } }
                    }
                }
            }
            Divider()
            HStack {
                Text(L10n.tr("auto.quit.requests.a.normal.quit.and.never"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(selectedApplication.map { store.isIgnored($0.bundleIdentifier) ? L10n.tr("resume.managing") : L10n.tr("ignore.app") } ?? L10n.tr("ignore.app")) {
                    guard let app = selectedApplication else { return }
                    store.setIgnored(!store.isIgnored(app.bundleIdentifier), for: app.bundleIdentifier)
                }
                .disabled(selectedApplication == nil)
                Button(L10n.tr("quit.app")) {
                    if let app = selectedApplication { store.terminate(app) }
                }
                .disabled(selectedApplication == nil)
                Button(L10n.tr("edit.rules")) { editingApplication = selectedApplication }
                    .disabled(selectedApplication == nil)
            }
            .padding(.horizontal, ToolStyle.inset).padding(.vertical, 12)
        }
        .navigationTitle(L10n.tr("automation"))
        .onAppear { store.setViewVisible(true) }
        .onDisappear { store.setViewVisible(false) }
        .searchable(text: $searchText, placement: .toolbar, prompt: L10n.tr("search.apps"))
        .toolbar {
            Toggle(isOn: Binding(get: { store.automationEnabled }, set: { store.setAutomationEnabled($0) })) { Label(L10n.tr("run.automatically"), systemImage: "bolt.badge.clock") }
                .toggleStyle(.button)
            Button { store.refresh() } label: { Label(L10n.tr("refresh"), systemImage: "arrow.clockwise") }
            Menu {
                Button(L10n.tr("memory.history"), systemImage: "chart.xyaxis.line") { showMemoryHistory = true }
                Button(L10n.tr("quit.history"), systemImage: "clock.arrow.circlepath") { showHistory = true }
                Divider()
                Toggle(L10n.tr("show.ignored.apps"), isOn: $includeIgnored)
                Divider()
                Button(L10n.tr("automation.settings")) { showAutomationSettings = true }
            } label: {
                Label(L10n.tr("more"), systemImage: "ellipsis.circle")
            }
        }
        .sheet(item: $editingApplication) { app in
            AppOffRuleEditor(application: app, initialRule: store.rule(for: app.bundleIdentifier)) { rule in
                store.setRule(rule, for: app.bundleIdentifier)
            }
        }
        .sheet(isPresented: $showHistory) {
            NavigationStack {
                Group {
                    if store.history.isEmpty {
                        ToolEmptyState(title: L10n.tr("no.quit.history"), symbol: "clock.arrow.circlepath")
                    } else {
                        List(store.history) { item in
                            LabeledContent {
                                Text(item.date, style: .relative).foregroundStyle(.secondary)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.applicationName)
                                    Text(item.reason).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .navigationTitle(L10n.tr("quit.history"))
                .toolbar {
                    Button(L10n.tr("clear"), role: .destructive) { store.clearHistory() }
                        .disabled(store.history.isEmpty)
                    Button(L10n.tr("done")) { showHistory = false }
                }
            }
            .frame(width: 520, height: 420)
        }
        .sheet(isPresented: $showMemoryHistory) {
            AppOffMemoryHistoryView()
                .environmentObject(store)
                .frame(width: 720, height: 460)
        }
        .sheet(isPresented: $showAutomationSettings) {
            AppOffAutomationSettingsView()
                .environmentObject(store)
                .frame(width: 480, height: 320)
        }
        .alert(L10n.tr("automation"), isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            if store.loginIssue {
                Button(L10n.tr("login.background.items")) { permissions.openSettings(for: .loginItems) }
            }
            Button(L10n.tr("ok"), role: .cancel) { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
    }

    private var selectedApplication: ManagedApplication? {
        filteredApplications.first { $0.id == selection }
    }

    private var filteredApplications: [ManagedApplication] {
        store.applications.filter { app in
            let matchesIgnored = includeIgnored || !store.isIgnored(app.bundleIdentifier)
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchesSearch = query.isEmpty
                || app.name.localizedCaseInsensitiveContains(query)
                || app.bundleIdentifier.localizedCaseInsensitiveContains(query)
            return matchesIgnored && matchesSearch
        }
    }

    private func backgroundText(_ app: ManagedApplication) -> String {
        guard let date = app.backgroundSince else { return L10n.tr("background") }
        return L10n.tr("background.appoffview", "\(date.formatted(.relative(presentation: .numeric).locale(L10n.current.locale)))")
    }
}

private struct AppOffMemoryHistoryView: View {
    @EnvironmentObject private var store: AppOffStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if store.memoryHistory.count < 2 {
                    ToolEmptyState(title: L10n.tr("collecting.memory.history"), symbol: "chart.xyaxis.line", message: L10n.tr("stay.here.a.few.seconds.to.see.trends"))
                } else {
                    Chart(store.memoryHistory) { sample in
                        AreaMark(
                            x: .value(L10n.tr("time"), sample.date),
                            y: .value(L10n.tr("app.memory"), sample.bytes)
                        )
                        .foregroundStyle(.blue.gradient)
                        .interpolationMethod(.catmullRom)

                        LineMark(
                            x: .value(L10n.tr("time"), sample.date),
                            y: .value(L10n.tr("app.memory"), sample.bytes)
                        )
                        .foregroundStyle(.blue)
                        .interpolationMethod(.catmullRom)
                    }
                    .chartYAxis {
                        AxisMarks(position: .leading) { value in
                            AxisGridLine()
                            AxisValueLabel {
                                if let bytes = value.as(UInt64.self) {
                                    Text(TAIOFormat.bytes(Int64(bytes)))
                                }
                            }
                        }
                    }
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: 6)) { value in
                            AxisGridLine()
                            AxisValueLabel(format: .dateTime.hour().minute())
                        }
                    }
                    .padding(20)
                }
            }
            .navigationTitle(L10n.tr("app.memory.history"))
            .toolbar { Button(L10n.tr("done")) { dismiss() } }
        }
    }
}

private struct AppOffAutomationSettingsView: View {
    @EnvironmentObject private var store: AppOffStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section(L10n.tr("protection")) {
                    Text(L10n.tr("taio.never.auto.quits.system.apps.the.frontmost"))
                    Text(L10n.tr("the.no.window.rule.pauses.when.window.counts"))
                        .foregroundStyle(.secondary)
                    Toggle(L10n.tr("launch.taio.at.login"), isOn: Binding(get: { store.launchAtLogin }, set: { store.setLaunchAtLogin($0) }))
                }

                Section(L10n.tr("total.memory.limit")) {
                    Stepper(
                        store.totalMemoryLimitMB == 0 ? L10n.tr("unlimited") : L10n.tr("quit.the.largest.app.above.mb.total", "\(store.totalMemoryLimitMB)"),
                        value: Binding(
                            get: { store.totalMemoryLimitMB },
                            set: { store.setTotalMemoryLimit($0) }
                        ),
                        in: 0...262_144,
                        step: 1024
                    )
                }
            }
            .toolForm()
            .navigationTitle(L10n.tr("automation.settings.appoffview"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L10n.tr("done")) { dismiss() } }
            }
        }
    }
}

private struct AppOffRuleEditor: View {
    @Environment(\.dismiss) private var dismiss
    let application: ManagedApplication
    let onSave: (AppOffRule) -> Void
    @State private var rule: AppOffRule

    init(application: ManagedApplication, initialRule: AppOffRule, onSave: @escaping (AppOffRule) -> Void) {
        self.application = application
        self.onSave = onSave
        _rule = State(initialValue: initialRule)
    }

    var body: some View {
        Form {
            Toggle(L10n.tr("manage.this.app"), isOn: $rule.isEnabled)
            Toggle(L10n.tr("quit.when.no.windows.are.visible"), isOn: $rule.closeWithoutWindows)
            Stepper(L10n.tr("background.over.min", "\(rule.backgroundMinutes)"), value: $rule.backgroundMinutes, in: 5...720, step: 5)
            Stepper(L10n.tr("memory.above", "\(rule.memoryLimitMB == 0 ? L10n.tr("unlimited") : "\(rule.memoryLimitMB) MB")"), value: $rule.memoryLimitMB, in: 0...32768, step: 256)
        }
        .toolForm()
        .frame(width: 440, height: 280)
        .navigationTitle(application.name)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(L10n.tr("cancel")) { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(L10n.tr("save")) { onSave(rule); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }
}
