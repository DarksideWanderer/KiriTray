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
            HStack { Text(L10n.tr("capture.settings")).font(.headline); Spacer(); Button(L10n.tr("done")) { dismiss() }.keyboardShortcut(.defaultAction) }.padding()
            TabView(selection: $tab) {
                Form {
                    ScreenshotLocationSettings(location: capture.screenshotSaveLocation)
                    Section(L10n.tr("selection.controls")) {
                        Text(L10n.tr("enter.copies.and.space.saves.both.regular.and"))
                        Text(L10n.tr("f.selects.the.whole.screen.for.screenshots.shift"))
                            .font(.caption).foregroundStyle(.secondary)
                        Toggle(L10n.tr("show.crosshairs"), isOn: $capture.selectionCrosshair)
                        Toggle(L10n.tr("show.tips.at.bottom"), isOn: $capture.selectionHints)
                    }
                    Section(L10n.tr("capture.and.save")) {
                        Toggle(L10n.tr("include.pointer.in.screenshots"), isOn: $capture.screenshotShowsCursor)
                        Picker(L10n.tr("delay.before.capture"), selection: $capture.delaySeconds) {
                            Text(L10n.tr("none")).tag(0); Text(L10n.tr("3.s")).tag(3); Text(L10n.tr("5.s")).tag(5); Text(L10n.tr("10.s")).tag(10)
                        }
                        Toggle(L10n.tr("reuse.last.area.copy.screenshots.immediately"), isOn: $capture.reuseLastRegion).disabled(!capture.hasLastRegion)
                        Text(L10n.tr("scroll.unfreezes.the.selection.scroll.manually.or.choose"))
                            .font(.caption).foregroundStyle(.secondary)
                    }

                }.toolForm().tabItem { Text(L10n.tr("screenshot")) }.tag(SectionTab.screenshot)
                Form {
                    Section(L10n.tr("global.shortcuts")) {
                        Picker(L10n.tr("shortcut.preset"), selection: $capture.shortcutPreset) {
                            Text(L10n.tr("a.capture.r.record")).tag(0)
                            Text(L10n.tr("2.capture.5.record")).tag(1)
                        }.onChange(of: capture.shortcutPreset) { _, _ in capture.registerShortcuts() }
                        Text(capture.shortcutStatus).foregroundStyle(.secondary)
                        Text(L10n.tr("choose.scroll.in.the.capture.toolbar.press.the"))
                    }
                }.toolForm().tabItem { Text(L10n.tr("shortcuts")) }.tag(SectionTab.shortcuts)
                Form {
                    Picker(L10n.tr("countdown"), selection: $capture.recordingDelay) {
                        ForEach([0, 3, 5, 10], id: \.self) { Text($0 == 0 ? L10n.tr("immediately") : L10n.tr("duration.seconds", "\($0)")).tag($0) }
                    }
                    Picker(L10n.tr("stop.after"), selection: $capture.recordingDuration) {
                        ForEach(RecordingStopSchedule.choices, id: \.self) { Text(RecordingStopSchedule.name($0)).tag($0) }
                    }
                    Toggle(L10n.tr("record.system.audio"), isOn: $capture.systemAudio)
                    Toggle(L10n.tr("record.microphone"), isOn: $capture.microphone)
                    Toggle(L10n.tr("record.pointer"), isOn: $capture.recordingShowsCursor)
                    Picker(L10n.tr("format.capturesettingsview"), selection: $capture.recordingFormat) { ForEach(RecordingFileFormat.allCases) { Text($0.title).tag($0).disabled($0 == .gif && !RecordingFileFormat.gifAvailable) } }
                    Picker(L10n.tr("resolution"), selection: $capture.recordingResolution) { ForEach(RecordingResolution.allCases) { Text($0.title).tag($0) } }
                    Picker(L10n.tr("frame.rate"), selection: $capture.frameRate) { Text("30 fps").tag(30); Text("60 fps").tag(60) }
                }.toolForm().disabled(capture.recording || capture.busy).tabItem { Text(L10n.tr("record")) }.tag(SectionTab.recording)
            }.padding([.horizontal, .bottom])
        }.frame(width: 650, height: 530)
    }
}

private struct ScreenshotLocationSettings: View {
    @ObservedObject var location: ScreenshotSaveLocation
    var body: some View {
        Section(L10n.tr("screenshot.and.scrolling.capture.folder")) {
            Text(location.displayPath)
                .font(.callout).textSelection(.enabled)
            HStack {
                Button(L10n.tr("choose.folder")) { location.chooseDirectory() }
                Button(L10n.tr("open.folder")) { location.showInFinder() }
                Button(L10n.tr("restore.defaults")) { try? location.setDirectory(nil) }.disabled(location.usesDefault)
                Spacer()
                Button(L10n.tr("legacy.screenshots")) { NSWorkspace.shared.open(ScreenshotExport.legacyDirectory) }
                    .disabled(!FileManager.default.fileExists(atPath: ScreenshotExport.legacyDirectory.path))
            }
            if let error = location.errorMessage { Text(error).font(.caption).foregroundStyle(.red) }
        }
    }
}
