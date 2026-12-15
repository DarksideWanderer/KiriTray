import SwiftUI

struct CaptureLauncher: View {
    let recording: Bool
    let busy: Bool
    let preset: Int
    @Binding var delay: Int
    @ObservedObject var location: ScreenshotSaveLocation
    let screenshot: () -> Void
    let record: () -> Void

    var body: some View {
        ToolLauncher(heading: L10n.tr("start.capture"), hint: L10n.tr("select.an.area.enter.copies.space.saves.scroll")) {
            ToolActionTile(title: L10n.tr("screenshot"), symbol: "camera.viewfinder", detail: L10n.tr("window.area.or.scrolling.capture"),
                           shortcut: preset == 0 ? "⌃⌥A" : "⌘⇧2") { screenshot() }
                .accessibilityIdentifier("capture.begin")
                .disabled(busy || recording)
            ToolActionTile(title: recording ? L10n.tr("stop.recording") : L10n.tr("record"),
                           symbol: recording ? "stop.circle.fill" : "record.circle",
                           detail: recording ? L10n.tr("save.current.recording") : L10n.tr("select.an.area.then.quality.and.timer"),
                           shortcut: preset == 0 ? "⌃⌥R" : "⌘⇧5", active: recording) {
                record()
            }.disabled(busy)
        } options: {
            ScreenshotDirectoryRow(location: location)
            Divider().padding(.leading, 44)
            ToolOptionRow(title: L10n.tr("capture.delay"), symbol: "timer") {
                Picker(L10n.tr("capture.delay"), selection: $delay) {
                    Text(L10n.tr("no.delay")).tag(0)
                    ForEach([3, 5, 10], id: \.self) { Text(L10n.tr("duration.seconds", "\($0)")).tag($0) }
                }.labelsHidden().fixedSize().disabled(busy)
            }
        }
    }
}

struct ScreenshotDirectoryRow: View {
    @ObservedObject var location: ScreenshotSaveLocation
    var body: some View {
        ToolOptionRow(title: L10n.tr("screenshot.folder"), symbol: "folder") {
            Button { location.showInFinder() } label: {
                Text(location.displayPath).lineLimit(1).truncationMode(.middle)
            }.buttonStyle(.link).help(L10n.tr("open.screenshot.folder.in.finder"))
            Button(L10n.tr("change")) { location.chooseDirectory() }
        }
        if let error = location.errorMessage {
            Text(error).font(.callout).foregroundStyle(.red).padding(.bottom, 10)
        }
    }
}
