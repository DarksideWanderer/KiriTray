import SwiftUI

@MainActor
final class RecordingStopSchedule {
    static let choices = [0, 15, 30, 60, 300, 600, 1800, 3600]
    static func name(_ seconds: Int) -> String {
        seconds == 0 ? L10n.tr("manual") : seconds < 60 ? L10n.tr("duration.seconds", "\(seconds)") : L10n.tr("recording.minutes", "\(seconds / 60)")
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
                Label(L10n.tr("record"), systemImage: "record.circle").font(.headline)
                Text(verbatim: "\(Int(size.width)) × \(Int(size.height))").monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Toggle(L10n.tr("system.audio"), isOn: $capture.systemAudio)
                Toggle(L10n.tr("microphone"), isOn: $capture.microphone)
                Toggle(L10n.tr("pointer"), isOn: $capture.recordingShowsCursor)
            }.toggleStyle(.checkbox)
            Divider()
            HStack {
                Text(L10n.tr("quality")).frame(width: 86, alignment: .leading)
                Picker(L10n.tr("quality"), selection: $capture.recordingResolution) {
                    Text(L10n.tr("recording.original")).tag(RecordingResolution.original)
                    Text("1080p").tag(RecordingResolution.fullHD)
                    Text("720p").tag(RecordingResolution.hd)
                }.labelsHidden()
                Picker(L10n.tr("frame.rate"), selection: $capture.frameRate) {
                    Text("30 fps").tag(30)
                    Text("60 fps").tag(60)
                }.labelsHidden().frame(width: 176)
            }
            HStack {
                Text(L10n.tr("recording.countdown")).frame(width: 86, alignment: .leading)
                Picker(L10n.tr("recording.countdown"), selection: $capture.recordingDelay) {
                    ForEach([0,3,5,10], id: \.self) { Text($0 == 0 ? L10n.tr("immediately") : L10n.tr("duration.seconds", "\($0)")).tag($0) }
                }.labelsHidden()
                Picker(L10n.tr("recording.format"), selection: $capture.recordingFormat) {
                    Text("MP4").tag(RecordingFileFormat.mp4)
                    Text("MOV").tag(RecordingFileFormat.mov)
                    Text("HEVC").tag(RecordingFileFormat.hevc)
                    if capture.recordingFormat == .gif || RecordingFileFormat.gifAvailable {
                        Text("GIF").tag(RecordingFileFormat.gif)
                    }
                }.labelsHidden().frame(width: 176)
            }
            HStack {
                Text(L10n.tr("stop.after")).frame(width: 86, alignment: .leading)
                Picker(L10n.tr("stop.after"), selection: $capture.recordingDuration) {
                    ForEach(RecordingStopSchedule.choices, id: \.self) { Text(RecordingStopSchedule.name($0)).tag($0) }
                }.labelsHidden()
            }
            Divider()
            HStack {
                Button(L10n.tr("reselect"), systemImage: "arrow.counterclockwise", action: reselect)
                Spacer()
                Button(L10n.tr("cancel"), action: cancel).keyboardShortcut(.cancelAction)
                Button(L10n.tr("start.recording"), systemImage: "record.circle", action: start)
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("capture.takeRecording")
            }
        }
        .pickerStyle(.segmented)
        .padding(14).frame(width: 608)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: ToolStyle.radius))
        .overlay(RoundedRectangle(cornerRadius: ToolStyle.radius).strokeBorder(.separator))
    }
}
