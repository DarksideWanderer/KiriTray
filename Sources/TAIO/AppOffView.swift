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
                title: "窗口统计需要屏幕录制权限",
                detail: "没有权限时 TAIO 仍可显示应用和内存，但不会执行“无可见窗口时退出”，避免误操作。"
            )

            Table(filteredApplications, selection: $selection) {
                TableColumn("应用") { app in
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
                TableColumn("状态") { app in
                    Label(app.isActive ? "正在使用" : backgroundText(app), systemImage: app.isActive ? "circle.fill" : "clock")
                        .foregroundStyle(app.isActive ? .green : .secondary)
                }
                .width(min: 120, ideal: 160)
                TableColumn("窗口") { app in Text("\(app.visibleWindowCount)").monospacedDigit() }
                    .width(55)
                TableColumn("内存") { app in
                    Text(TAIOFormat.bytes.string(fromByteCount: Int64(app.memoryBytes))).monospacedDigit()
                }
                .width(90)
                TableColumn("规则") { app in
                    Text(store.rule(for: app.bundleIdentifier).isEnabled ? "已启用" : "关闭")
                        .foregroundStyle(store.rule(for: app.bundleIdentifier).isEnabled ? .blue : .secondary)
                }
                .width(70)
            }
            .alternatingRowBackgrounds(.disabled)
            .scrollContentBackground(.hidden)
            .overlay {
                if filteredApplications.isEmpty {
                    ToolEmptyState(title: searchText.isEmpty ? "暂无可管理的应用" : "没有匹配的应用",
                                   symbol: "bolt.badge.clock",
                                   message: searchText.isEmpty ? "打开应用后，可在此为它配置自动退出规则。" : "请尝试应用名或其他关键词。") {
                        if !searchText.isEmpty { Button("清除搜索") { searchText = "" } }
                    }
                }
            }
            Divider()
            HStack {
                Text("自动退出只发送正常退出请求，不会强制结束进程。")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(selectedApplication.map { store.isIgnored($0.bundleIdentifier) ? "恢复管理" : "忽略应用" } ?? "忽略应用") {
                    guard let app = selectedApplication else { return }
                    store.setIgnored(!store.isIgnored(app.bundleIdentifier), for: app.bundleIdentifier)
                }
                .disabled(selectedApplication == nil)
                Button("退出应用") {
                    if let app = selectedApplication { store.terminate(app) }
                }
                .disabled(selectedApplication == nil)
                Button("设置规则…") { editingApplication = selectedApplication }
                    .disabled(selectedApplication == nil)
            }
            .padding(.horizontal, ToolStyle.inset).padding(.vertical, 12)
        }
        .navigationTitle("自动化规则")
        .onAppear { store.setViewVisible(true) }
        .onDisappear { store.setViewVisible(false) }
        .searchable(text: $searchText, placement: .toolbar, prompt: "搜索应用")
        .toolbar {
            Toggle(isOn: Binding(get: { store.automationEnabled }, set: { store.setAutomationEnabled($0) })) { Label("自动执行", systemImage: "bolt.badge.clock") }
                .toggleStyle(.button)
            Button { store.refresh() } label: { Label("刷新", systemImage: "arrow.clockwise") }
            Menu {
                Button("内存历史", systemImage: "chart.xyaxis.line") { showMemoryHistory = true }
                Button("退出历史", systemImage: "clock.arrow.circlepath") { showHistory = true }
                Divider()
                Toggle("显示已忽略应用", isOn: $includeIgnored)
                Divider()
                Button("自动化设置…") { showAutomationSettings = true }
            } label: {
                Label("更多", systemImage: "ellipsis.circle")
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
                        ToolEmptyState(title: "暂无退出历史", symbol: "clock.arrow.circlepath")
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
                .navigationTitle("退出历史")
                .toolbar {
                    Button("清空", role: .destructive) { store.clearHistory() }
                        .disabled(store.history.isEmpty)
                    Button("完成") { showHistory = false }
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
        .alert("自动化规则", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("好") { store.errorMessage = nil }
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
        guard let date = app.backgroundSince else { return "后台" }
        return "后台 \(date.formatted(.relative(presentation: .numeric)))"
    }
}

private struct AppOffMemoryHistoryView: View {
    @EnvironmentObject private var store: AppOffStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if store.memoryHistory.count < 2 {
                    ToolEmptyState(title: "正在收集内存历史", symbol: "chart.xyaxis.line", message: "停留在自动化规则页几秒后即可看到趋势。开启自动执行后，离开页面仍会采样。")
                } else {
                    Chart(store.memoryHistory) { sample in
                        AreaMark(
                            x: .value("时间", sample.date),
                            y: .value("应用内存", sample.bytes)
                        )
                        .foregroundStyle(.blue.gradient)
                        .interpolationMethod(.catmullRom)

                        LineMark(
                            x: .value("时间", sample.date),
                            y: .value("应用内存", sample.bytes)
                        )
                        .foregroundStyle(.blue)
                        .interpolationMethod(.catmullRom)
                    }
                    .chartYAxis {
                        AxisMarks(position: .leading) { value in
                            AxisGridLine()
                            AxisValueLabel {
                                if let bytes = value.as(UInt64.self) {
                                    Text(TAIOFormat.bytes.string(fromByteCount: Int64(bytes)))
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
            .navigationTitle("应用内存历史")
            .toolbar { Button("完成") { dismiss() } }
        }
    }
}

private struct AppOffAutomationSettingsView: View {
    @EnvironmentObject private var store: AppOffStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("保护") {
                    Text("TAIO 永远不会自动退出系统应用、当前前台应用、自身进程或忽略清单中的应用。")
                    Text("窗口统计不准确时，“无窗口退出”规则会自动暂停。")
                        .foregroundStyle(.secondary)
                    Toggle("登录时启动 TAIO", isOn: Binding(get: { store.launchAtLogin }, set: { store.setLaunchAtLogin($0) }))
                }

                Section("总内存阈值") {
                    Stepper(
                        store.totalMemoryLimitMB == 0 ? "不限制" : "超过 \(store.totalMemoryLimitMB) MB 时退出最大占用应用",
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
            .navigationTitle("自动化设置")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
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
            Toggle("管理这个应用", isOn: $rule.isEnabled)
            Toggle("没有可见窗口时退出", isOn: $rule.closeWithoutWindows)
            Stepper("后台超过 \(rule.backgroundMinutes) 分钟", value: $rule.backgroundMinutes, in: 5...720, step: 5)
            Stepper("内存超过 \(rule.memoryLimitMB == 0 ? "不限制" : "\(rule.memoryLimitMB) MB")", value: $rule.memoryLimitMB, in: 0...32768, step: 256)
        }
        .toolForm()
        .frame(width: 440, height: 280)
        .navigationTitle(application.name)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { onSave(rule); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }
}
