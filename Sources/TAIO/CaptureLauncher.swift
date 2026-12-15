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
        ToolLauncher(heading: "开始捕获", hint: "选好区域后按 Enter 复制，按 Space 保存。点「长截图」解除定格，按 F 选择全屏。") {
            ToolActionTile(title: "截图", symbol: "camera.viewfinder", detail: "窗口、区域或长截图",
                           shortcut: preset == 0 ? "⌃⌥A" : "⌘⇧2") { screenshot() }
                .disabled(busy || recording)
            ToolActionTile(title: recording ? "停止录屏" : "录屏",
                           symbol: recording ? "stop.circle.fill" : "record.circle",
                           detail: recording ? "保存当前录制" : "选区后设置画质与定时",
                           shortcut: preset == 0 ? "⌃⌥R" : "⌘⇧5", active: recording) {
                record()
            }.disabled(busy)
        } options: {
            ScreenshotDirectoryRow(location: location)
            Divider().padding(.leading, 44)
            ToolOptionRow(title: "截图延时", symbol: "timer") {
                Picker("截图延时", selection: $delay) {
                    Text("无延时").tag(0)
                    ForEach([3, 5, 10], id: \.self) { Text("\($0) 秒").tag($0) }
                }.labelsHidden().fixedSize().disabled(busy)
            }
        }
    }
}

struct ScreenshotDirectoryRow: View {
    @ObservedObject var location: ScreenshotSaveLocation
    var body: some View {
        ToolOptionRow(title: "截图目录", symbol: "folder") {
            Button { location.showInFinder() } label: {
                Text(location.displayPath).lineLimit(1).truncationMode(.middle)
            }.buttonStyle(.link).help("在 Finder 中打开截图目录")
            Button("更改…") { location.chooseDirectory() }
        }
        if let error = location.errorMessage {
            Text(error).font(.callout).foregroundStyle(.red).padding(.bottom, 10)
        }
    }
}
