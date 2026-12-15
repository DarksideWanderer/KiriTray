import SwiftUI
import Translation

struct ScreenshotView: View {
    @EnvironmentObject private var store: ScreenshotStore
    @EnvironmentObject private var capture: CaptureCoordinator
    @EnvironmentObject private var permissions: PermissionCenter
    @State private var showCaptureSettings = false
    @State private var annotationRevision: UUID?
    @State private var pendingRelease: UUID?
    @State private var showPinLibrary = false
    @State private var textPresented = false
    @State private var actualSize = false
    @State private var translatedText = ""
    @State private var targetLanguageIdentifier = "en"
    @State private var translationConfiguration: TranslationSession.Configuration?

    var body: some View {
        VStack(spacing: 0) {
            PermissionInlineBanner(
                permission: .screenRecording,
                title: "截图和录屏需要屏幕录制权限",
                detail: "授权后即可读取窗口、捕获画面和录制系统音频。"
            )

            if let image = store.image {
                screenshotResult(image)
            } else {
                CaptureLauncher(recording: capture.recording, busy: capture.busy, preset: capture.shortcutPreset,
                                delay: $capture.delaySeconds, location: capture.screenshotSaveLocation,
                                screenshot: { capture.begin(record: false) }, record: capture.toggleRecording)
            }
        }
        .navigationTitle("截图与录屏")
        .alert("屏幕捕获", isPresented: Binding(get: { capture.errorMessage != nil }, set: { if !$0 { capture.errorMessage = nil } })) {
            Button("好") { capture.errorMessage = nil }
        } message: { Text(capture.errorMessage ?? "") }
        .sheet(isPresented: $showCaptureSettings) { CaptureSettingsView(capture: capture) }
        .toolbar {
            if store.image != nil {
                Button("截图", systemImage: "camera.viewfinder") { capture.begin(record: false) }
                    .disabled(capture.busy || capture.recording).help("新截图")
            }
            if capture.isLongCapturing {
                Button("取消长截图", systemImage: "xmark.circle") { capture.cancelLongCapture() }
            }
            if capture.recording {
                if let start = capture.startedAt { Text(start, style: .timer).monospacedDigit() }
                Button("停止录屏", systemImage: "stop.circle.fill") { capture.toggleRecording() }
                    .tint(.red).disabled(capture.busy)
            }
            if capture.exportingGIF { ProgressView().controlSize(.small).help("正在导出 GIF") }
            Menu {
                if store.image != nil && !capture.recording {
                    Button("开始录屏", systemImage: "record.circle") { capture.toggleRecording() }.disabled(capture.busy)
                }
                if let url = capture.lastRecording {
                    Button("显示最近录屏", systemImage: "film") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
                Button("贴图库", systemImage: "photo.stack") { showPinLibrary = true }
                Button("打开截图目录", systemImage: "folder") { capture.screenshotSaveLocation.showInFinder() }
                if FileManager.default.fileExists(atPath: ScreenshotExport.legacyDirectory.path) {
                    Button("打开旧版截图", systemImage: "clock.arrow.circlepath") { NSWorkspace.shared.open(ScreenshotExport.legacyDirectory) }
                }
                if capture.hasLastRegion {
                    Divider()
                    Toggle("直接捕获上次区域", isOn: $capture.reuseLastRegion)
                    Button("清除上次区域") { capture.clearLastRegion() }
                }
            } label: { Label("更多捕获操作", systemImage: "ellipsis.circle") }
            Button("截图与录屏设置", systemImage: "gearshape") { showCaptureSettings = true }.help("截图与录屏设置")
        }
        .sheet(isPresented: $textPresented) { recognitionSheet }
        .alert("截图操作失败", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("好") { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "未知错误") }
        .confirmationDialog("清除截图预览？", isPresented: Binding(
            get: { pendingRelease != nil }, set: { if !$0 { pendingRelease = nil } }
        ), titleVisibility: .visible, presenting: pendingRelease) { revision in
            Button("清除预览", role: .destructive) {
                if revision == store.imageRevision { store.releasePreview() }
            }
        } message: { _ in
            Text(store.latestURL == nil ? "当前截图尚未存储，清除后无法在此恢复。" : "已保存的文件和贴图会保留。")
        }
        .sheet(isPresented: Binding(get: { annotationRevision != nil }, set: { if !$0 { annotationRevision = nil } })) {
            if let image = store.image, let revision = annotationRevision {
                ScreenshotAnnotationEditor(image: image) { edited in
                    guard revision == store.imageRevision else { return }
                    store.applyEditedImage(edited)
                }
            }
        }
        .sheet(isPresented: $showPinLibrary) {
            PinLibraryView()
                .environmentObject(store)
                .frame(width: 760, height: 560)
        }
        .translationTask(translationConfiguration) { session in
            let revision = store.imageRevision
            let text = store.recognizedText
            guard !text.isEmpty else { return }
            do {
                let response = try await session.translate(text)
                guard !Task.isCancelled, store.imageRevision == revision, store.recognizedText == text else { return }
                translatedText = response.targetText
            } catch {
                guard !Task.isCancelled, store.imageRevision == revision, store.recognizedText == text else { return }
                store.errorMessage = "翻译失败：\(error.localizedDescription)"
            }
        }
        .onChange(of: store.imageRevision) { _, _ in
            translatedText = ""
            translationConfiguration = nil
            annotationRevision = nil
            pendingRelease = nil
            actualSize = false
            textPresented = false
        }
    }

    private func screenshotResult(_ image: NSImage) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                ToolGlyph(symbol: "photo", size: 32)
                VStack(alignment: .leading, spacing: 3) {
                    Text(store.latestURL?.lastPathComponent ?? (store.copied ? "已复制到剪贴板" : "截图预览"))
                        .font(.headline).lineLimit(1).truncationMode(.middle)
                    if let url = store.latestURL {
                        Text((url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                            .foregroundStyle(.secondary).font(.callout)
                    } else {
                        Text("未保存到文件").font(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if let url = store.latestURL {
                    Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.fixedSize()
                }
                Button("清除预览", systemImage: "xmark") { pendingRelease = store.imageRevision }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("清除预览")
            }
            ZStack {
                Color(nsColor: .underPageBackgroundColor).opacity(0.55)
                if actualSize {
                    ScrollView([.horizontal, .vertical]) { Image(nsImage: image).fixedSize().padding(14) }
                } else {
                    GeometryReader { area in
                        Image(nsImage: image).resizable().scaledToFit()
                            .frame(maxWidth: min(image.size.width, area.size.width),
                                   maxHeight: min(image.size.height, area.size.height))
                            .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }.padding(16)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: ToolStyle.radius)).toolSurface()
            .onTapGesture(count: 2) { actualSize.toggle() }
            HStack(spacing: 12) {
                Button(actualSize ? "适应窗口" : "原始大小", systemImage: actualSize ? "arrow.down.right.and.arrow.up.left" : "plus.magnifyingglass") {
                    actualSize.toggle()
                }
                Button("标注", systemImage: "pencil.tip") { annotationRevision = store.imageRevision }
                Button("识别文字", systemImage: "text.viewfinder") {
                    textPresented = true
                    if store.recognizedText.isEmpty { store.recognizeText() }
                }
                Menu {
                    Button("贴图", systemImage: "pin") { store.pin() }
                    Menu("添加外壳") {
                        ForEach(ScreenshotShellStyle.allCases) { style in
                            Button(style.title, systemImage: style.symbol) {
                                if style == .none { store.resetShell() } else { store.applyShell(style) }
                            }
                        }
                    }
                    Divider()
                    Button("在预览中打开") { store.annotateInPreview() }.disabled(store.latestURL == nil)
                    Button("用其他 App 打开…") { store.openWithApplication() }.disabled(store.latestURL == nil)
                } label: { Label("更多", systemImage: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                Spacer(minLength: 4)
                Button("另存为…") { store.saveAs() }.buttonStyle(.bordered)
                Button("复制", systemImage: "doc.on.doc") { store.copyImage() }
                    .buttonStyle(.borderedProminent)
            }
            .buttonStyle(.borderless).labelStyle(.titleAndIcon).lineLimit(1)
            .padding(.vertical, 3)
        }
        .padding(ToolStyle.inset)
    }

    private var recognitionSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("识别文字", systemImage: "text.viewfinder").font(.headline)
                if store.isRecognizing { ProgressView().controlSize(.small) }
                Spacer()
                Button("重新识别") { store.recognizeText() }.disabled(store.isRecognizing)
                Button("完成") { textPresented = false }.keyboardShortcut(.defaultAction)
            }
            if store.recognizedText.isEmpty {
                ToolEmptyState(title: store.isRecognizing ? "正在识别" : "没有找到文字", symbol: "text.viewfinder",
                               message: store.isRecognizing ? "正在本机处理当前截图" : "请检查截图中的文字是否清晰。") { EmptyView() }
            } else {
                recognizedBlock(store.recognizedText)
                if !translatedText.isEmpty {
                    HStack {
                        Text("译文").font(.headline)
                        Spacer()
                        Button("复制译文") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(translatedText, forType: .string)
                        }
                    }
                    recognizedBlock(translatedText)
                }
            }
            HStack {
                Button("复制原文") { store.copyText() }
                Spacer()
                Picker("翻译为", selection: $targetLanguageIdentifier) {
                    Text("中文").tag("zh-Hans")
                    Text("English").tag("en")
                    Text("日本語").tag("ja")
                    Text("한국어").tag("ko")
                    Text("Français").tag("fr")
                    Text("Deutsch").tag("de")
                    Text("Español").tag("es")
                }.fixedSize()
                Button("翻译") {
                    translationConfiguration = .init(source: nil, target: Locale.Language(identifier: targetLanguageIdentifier))
                }
            }.disabled(store.recognizedText.isEmpty)
        }
        .padding(ToolStyle.inset).frame(width: 560, height: 430)
    }

    private func recognizedBlock(_ text: String) -> some View {
        ScrollView {
            Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(14)
        }.toolSurface()
    }
}

private struct PinLibraryView: View {
    @EnvironmentObject private var store: ScreenshotStore
    @Environment(\.dismiss) private var dismiss
    private let columns = [GridItem(.adaptive(minimum: 160), spacing: 14)]

    var body: some View {
        NavigationStack {
            Group {
                if store.pinLibrary.isEmpty {
                    ToolEmptyState(title: "贴图库为空", symbol: "photo.stack", message: "在截图预览中选择「更多」里的「贴图」即可保存到这里。")
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(store.pinLibrary) { item in
                                VStack(alignment: .leading, spacing: 7) {
                                    FilePreview(url: item.url, maxPixels: 400)
                                        .frame(height: 110)
                                        .frame(maxWidth: .infinity)
                                        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                    Text(item.createdAt, style: .date)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) { store.showPinned(item) }
                                .contextMenu {
                                    Button("显示贴图") { store.showPinned(item) }
                                    Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                                    Divider()
                                    Button("删除", role: .destructive) { store.removePin(item.url) }
                                }
                            }
                        }
                        .padding(18)
                    }
                }
            }
            .navigationTitle("贴图库")
            .toolbar { Button("完成") { dismiss() } }
        }
    }
}
