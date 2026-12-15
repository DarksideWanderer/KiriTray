import SwiftUI

struct CaptureSettingsView: View {
    enum SectionTab: Hashable { case screenshot, shortcuts, recording }
    @ObservedObject var capture: CaptureCoordinator
    @State private var tab: SectionTab

    init(capture: CaptureCoordinator, initialTab: SectionTab = .screenshot) {
        self.capture = capture
        _tab = State(initialValue: initialTab)
    }
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            HStack { Text("截图与录屏设置").font(.headline); Spacer(); Button("完成") { dismiss() }.keyboardShortcut(.defaultAction) }.padding()
            TabView(selection: $tab) {
                Form {
                    ScreenshotLocationSettings(location: capture.screenshotSaveLocation)
                    Section("选区操作") {
                        Text("普通截图和长截图都用 Enter 复制、Space 保存。录屏选区保持实时显示。")
                        Text("截图用 F 选择全屏，按住 Shift 多选窗口。录屏用空格选择全屏。Esc 取消。")
                            .font(.caption).foregroundStyle(.secondary)
                        Toggle("显示十字辅助线", isOn: $capture.selectionCrosshair)
                        Toggle("显示底部操作提示", isOn: $capture.selectionHints)
                    }
                    Section("截图与保存") {
                        Toggle("截图包含鼠标光标", isOn: $capture.screenshotShowsCursor)
                        Picker("截图前延时", selection: $capture.delaySeconds) {
                            Text("不延时").tag(0); Text("3 秒").tag(3); Text("5 秒").tag(5); Text("10 秒").tag(10)
                        }
                        Toggle("直接捕获上次区域（截图直接复制）", isOn: $capture.reuseLastRegion).disabled(!capture.hasLastRegion)
                        Text("选择「长截图」后解冻，可手动滚动或点「自动滚动」。请将选区中心放在可以滚动的区域。")
                            .font(.caption).foregroundStyle(.secondary)
                    }

                }.toolForm().tabItem { Text("截图") }.tag(SectionTab.screenshot)
                Form {
                    Section("全局快捷键") {
                        Picker("快捷键方案", selection: $capture.shortcutPreset) {
                            Text("⌃⌥A 截图 / ⌃⌥R 录屏").tag(0)
                            Text("⌘⇧2 截图 / ⌘⇧5 录屏").tag(1)
                        }.onChange(of: capture.shortcutPreset) { _, _ in capture.registerShortcuts() }
                        Text(capture.shortcutStatus).foregroundStyle(.secondary)
                        Text("长截图从截图选区工具栏进入。再次按录屏快捷键可停止录制。")
                    }
                }.toolForm().tabItem { Text("快捷键") }.tag(SectionTab.shortcuts)
                Form {
                    Picker("开始倒计时", selection: $capture.recordingDelay) {
                        ForEach([0, 3, 5, 10], id: \.self) { Text($0 == 0 ? "立即" : "\($0) 秒").tag($0) }
                    }
                    Picker("定时停止", selection: $capture.recordingDuration) {
                        ForEach(RecordingStopSchedule.choices, id: \.self) { Text(RecordingStopSchedule.name($0)).tag($0) }
                    }
                    Toggle("录制系统声音", isOn: $capture.systemAudio)
                    Toggle("录制麦克风", isOn: $capture.microphone)
                    Toggle("录制鼠标光标", isOn: $capture.recordingShowsCursor)
                    Picker("格式", selection: $capture.recordingFormat) { ForEach(RecordingFileFormat.allCases) { Text($0.title).tag($0).disabled($0 == .gif && !RecordingFileFormat.gifAvailable) } }
                    Picker("分辨率", selection: $capture.recordingResolution) { ForEach(RecordingResolution.allCases) { Text($0.title).tag($0) } }
                    Picker("帧率", selection: $capture.frameRate) { Text("30 fps").tag(30); Text("60 fps").tag(60) }
                }.toolForm().disabled(capture.recording || capture.busy).tabItem { Text("录屏") }.tag(SectionTab.recording)
            }.padding([.horizontal, .bottom])
        }.frame(width: 650, height: 530)
    }
}

private struct ScreenshotLocationSettings: View {
    @ObservedObject var location: ScreenshotSaveLocation
    var body: some View {
        Section("截图与长截图保存目录") {
            Text(location.displayPath)
                .font(.callout).textSelection(.enabled)
            HStack {
                Button("选择目录…") { location.chooseDirectory() }
                Button("打开目录") { location.showInFinder() }
                Button("恢复默认") { try? location.setDirectory(nil) }.disabled(location.usesDefault)
                Spacer()
                Button("旧版截图") { NSWorkspace.shared.open(ScreenshotExport.legacyDirectory) }
                    .disabled(!FileManager.default.fileExists(atPath: ScreenshotExport.legacyDirectory.path))
            }
            if let error = location.errorMessage { Text(error).font(.caption).foregroundStyle(.red) }
        }
    }
}
