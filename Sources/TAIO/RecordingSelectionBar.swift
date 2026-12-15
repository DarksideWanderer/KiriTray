import SwiftUI

@MainActor
final class RecordingStopSchedule {
    static let choices = [0, 15, 30, 60, 300, 600, 1800, 3600]
    static func name(_ seconds: Int) -> String {
        seconds == 0 ? "手动" : seconds < 60 ? "\(seconds) 秒" : "\(seconds / 60) 分"
    }
    private var pending: Task<Void, Never>?
    func arm(seconds: Int, stop: @escaping @MainActor () -> Void) {
        cancel()
        guard seconds > 0 else { return }
        pending = Task {
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard !Task.isCancelled else { return }
            stop()
        }
    }
    func cancel() { pending?.cancel(); pending = nil }
    deinit { pending?.cancel() }
}

struct RecordingSelectionBar: View {
    @ObservedObject var capture: CaptureCoordinator
    let pixels: CGSize
    let start: () -> Void
    let reselect: () -> Void
    let cancel: () -> Void

    static func placement(size: CGSize, in bounds: CGRect, target: CGRect) -> CGRect {
        let x = min(max(bounds.minX + 10, target.midX - size.width / 2), bounds.maxX - 10 - size.width)
        let below = target.minY - size.height - 10
        let above = target.maxY + 10
        let y = below >= bounds.minY + 10 ? below :
            (above + size.height <= bounds.maxY - 10 ? above : bounds.minY + 18)
        return CGRect(origin: CGPoint(x: x, y: y), size: size).integral
    }

    var body: some View {
        let size = capture.recordingResolution.pixels(pixels)
        VStack(spacing: 11) {
            HStack {
                Label("录屏", systemImage: "record.circle").font(.headline)
                Text(verbatim: "\(Int(size.width)) × \(Int(size.height))").monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Toggle("系统声音", isOn: $capture.systemAudio)
                Toggle("麦克风", isOn: $capture.microphone)
                Toggle("光标", isOn: $capture.recordingShowsCursor)
            }.toggleStyle(.checkbox)
            Divider()
            HStack {
                Text("清晰度").frame(width: 60, alignment: .leading)
                Picker("清晰度", selection: $capture.recordingResolution) {
                    Text("原始").tag(RecordingResolution.original)
                    Text("1080p").tag(RecordingResolution.fullHD)
                    Text("720p").tag(RecordingResolution.hd)
                }.labelsHidden()
                Picker("帧率", selection: $capture.frameRate) {
                    Text("30 fps").tag(30)
                    Text("60 fps").tag(60)
                }.labelsHidden().frame(width: 176)
            }
            HStack {
                Text("倒计时").frame(width: 60, alignment: .leading)
                Picker("倒计时", selection: $capture.recordingDelay) {
                    ForEach([0,3,5,10], id: \.self) { Text($0 == 0 ? "立即" : "\($0) 秒").tag($0) }
                }.labelsHidden()
                Picker("录屏格式", selection: $capture.recordingFormat) {
                    Text("MP4").tag(RecordingFileFormat.mp4)
                    Text("MOV").tag(RecordingFileFormat.mov)
                    Text("HEVC").tag(RecordingFileFormat.hevc)
                    if capture.recordingFormat == .gif || RecordingFileFormat.gifAvailable {
                        Text("GIF").tag(RecordingFileFormat.gif)
                    }
                }.labelsHidden().frame(width: 176)
            }
            HStack {
                Text("定时停止").frame(width: 60, alignment: .leading)
                Picker("定时停止", selection: $capture.recordingDuration) {
                    ForEach(RecordingStopSchedule.choices, id: \.self) { Text(RecordingStopSchedule.name($0)).tag($0) }
                }.labelsHidden()
            }
            Divider()
            HStack {
                Button("重新选择", systemImage: "arrow.counterclockwise", action: reselect)
                Spacer()
                Button("取消", action: cancel).keyboardShortcut(.cancelAction)
                Button("开始录屏", systemImage: "record.circle", action: start)
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("capture.开始录屏")
            }
        }
        .pickerStyle(.segmented)
        .padding(14).frame(width: 552)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: ToolStyle.radius))
        .overlay(RoundedRectangle(cornerRadius: ToolStyle.radius).strokeBorder(.separator))
    }
}
