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
                title: L10n.tr("capture.requires.screen.recording.permission"),
                detail: L10n.tr("grant.access.to.read.windows.and.capture.screens")
            )

            if let image = store.image {
                screenshotResult(image)
            } else {
                CaptureLauncher(recording: capture.recording, busy: capture.busy, preset: capture.shortcutPreset,
                                delay: $capture.delaySeconds, location: capture.screenshotSaveLocation,
                                screenshot: { capture.begin(record: false) }, record: capture.toggleRecording)
            }
        }
        .navigationTitle(L10n.tr("screen.capture"))
        .alert(L10n.tr("screen.capture.screenshotview"), isPresented: Binding(get: { capture.errorMessage != nil }, set: { if !$0 { capture.errorMessage = nil } })) {
            if let permission = capture.permissionIssue {
                Button(L10n.tr("permission.open.section", PermissionCenter.descriptor(for: permission).title)) {
                    permissions.openSettings(for: permission)
                }
            }
            Button(L10n.tr("ok"), role: .cancel) { capture.errorMessage = nil }
        } message: { Text(capture.errorMessage ?? "") }
        .sheet(isPresented: $showCaptureSettings) { CaptureSettingsView(capture: capture) }
        .toolbar {
            if store.image != nil {
                Button(L10n.tr("screenshot"), systemImage: "camera.viewfinder") { capture.begin(record: false) }
                    .disabled(capture.busy || capture.recording).help(L10n.tr("new.screenshot"))
            }
            if capture.isLongCapturing {
                Button(L10n.tr("cancel.scrolling.capture"), systemImage: "xmark.circle") { capture.cancelLongCapture() }
            }
            if capture.recording {
                if let start = capture.startedAt { Text(start, style: .timer).monospacedDigit() }
                Button(L10n.tr("stop.recording"), systemImage: "stop.circle.fill") { capture.toggleRecording() }
                    .tint(.red).disabled(capture.busy)
            }
            if capture.exportingGIF { ProgressView().controlSize(.small).help(L10n.tr("exporting.gif")) }
            Menu {
                if store.image != nil && !capture.recording {
                    Button(L10n.tr("start.recording"), systemImage: "record.circle") { capture.toggleRecording() }.disabled(capture.busy)
                }
                if let url = capture.lastRecording {
                    Button(L10n.tr("show.last.recording"), systemImage: "film") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
                Button(L10n.tr("pinned.images"), systemImage: "photo.stack") { showPinLibrary = true }
                Button(L10n.tr("open.screenshot.folder"), systemImage: "folder") { capture.screenshotSaveLocation.showInFinder() }
                if FileManager.default.fileExists(atPath: ScreenshotExport.legacyDirectory.path) {
                    Button(L10n.tr("open.legacy.screenshots"), systemImage: "clock.arrow.circlepath") { NSWorkspace.shared.open(ScreenshotExport.legacyDirectory) }
                }
                if capture.hasLastRegion {
                    Divider()
                    Toggle(L10n.tr("reuse.last.selection"), isOn: $capture.reuseLastRegion)
                    Button(L10n.tr("clear.last.selection")) { capture.clearLastRegion() }
                }
            } label: { Label(L10n.tr("more.capture.options"), systemImage: "ellipsis.circle") }
            Button(L10n.tr("capture.settings"), systemImage: "gearshape") { showCaptureSettings = true }.help(L10n.tr("capture.settings"))
        }
        .sheet(isPresented: $textPresented) { recognitionSheet }
        .alert(L10n.tr("capture.failed"), isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button(L10n.tr("ok")) { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? L10n.tr("unknown.error")) }
        .confirmationDialog(L10n.tr("clear.screenshot.preview"), isPresented: Binding(
            get: { pendingRelease != nil }, set: { if !$0 { pendingRelease = nil } }
        ), titleVisibility: .visible, presenting: pendingRelease) { revision in
            Button(L10n.tr("clear.preview"), role: .destructive) {
                if revision == store.imageRevision { store.releasePreview() }
            }
        } message: { _ in
            Text(store.latestURL == nil ? L10n.tr("this.screenshot.is.unsaved.clearing.removes.it.permanently") : L10n.tr("saved.files.and.pins.will.remain"))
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
                store.errorMessage = L10n.tr("translation.failed", "\(error.localizedDescription)")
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
                    Text(store.latestURL?.lastPathComponent ?? (store.copied ? L10n.tr("copied.to.clipboard") : L10n.tr("screenshot.preview")))
                        .font(.headline).lineLimit(1).truncationMode(.middle)
                    if let url = store.latestURL {
                        Text((url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                            .foregroundStyle(.secondary).font(.callout)
                    } else {
                        Text(L10n.tr("unsaved")).font(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if let url = store.latestURL {
                    Button(L10n.tr("show.in.finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }.fixedSize()
                }
                Button(L10n.tr("clear.preview"), systemImage: "xmark") { pendingRelease = store.imageRevision }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help(L10n.tr("clear.preview"))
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
                Button(actualSize ? L10n.tr("fit.to.window") : L10n.tr("actual.size"), systemImage: actualSize ? "arrow.down.right.and.arrow.up.left" : "plus.magnifyingglass") {
                    actualSize.toggle()
                }
                Button(L10n.tr("annotate"), systemImage: "pencil.tip") { annotationRevision = store.imageRevision }
                Button(L10n.tr("recognize.text"), systemImage: "text.viewfinder") {
                    textPresented = true
                    if store.recognizedText.isEmpty { store.recognizeText() }
                }
                Menu {
                    Button(L10n.tr("pin.image"), systemImage: "pin") { store.pin() }
                    Menu(L10n.tr("add.frame")) {
                        ForEach(ScreenshotShellStyle.allCases) { style in
                            Button(style.title, systemImage: style.symbol) {
                                if style == .none { store.resetShell() } else { store.applyShell(style) }
                            }
                        }
                    }
                    Divider()
                    Button(L10n.tr("open.in.preview")) { store.annotateInPreview() }.disabled(store.latestURL == nil)
                    Button(L10n.tr("open.with.another.app")) { store.openWithApplication() }.disabled(store.latestURL == nil)
                } label: { Label(L10n.tr("more"), systemImage: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                Spacer(minLength: 4)
                Button(L10n.tr("save.as")) { store.saveAs() }.buttonStyle(.bordered)
                Button(L10n.tr("copy"), systemImage: "doc.on.doc") { store.copyImage() }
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
                Label(L10n.tr("recognize.text"), systemImage: "text.viewfinder").font(.headline)
                if store.isRecognizing { ProgressView().controlSize(.small) }
                Spacer()
                Button(L10n.tr("recognize.again")) { store.recognizeText() }.disabled(store.isRecognizing)
                Button(L10n.tr("done")) { textPresented = false }.keyboardShortcut(.defaultAction)
            }
            if store.recognizedText.isEmpty {
                ToolEmptyState(title: store.isRecognizing ? L10n.tr("recognizing") : L10n.tr("no.text.found"), symbol: "text.viewfinder",
                               message: store.isRecognizing ? L10n.tr("processing.screenshot.locally") : L10n.tr("check.that.the.text.is.legible")) { EmptyView() }
            } else {
                recognizedBlock(store.recognizedText)
                if !translatedText.isEmpty {
                    HStack {
                        Text(L10n.tr("translation")).font(.headline)
                        Spacer()
                        Button(L10n.tr("copy.translation")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(translatedText, forType: .string)
                        }
                    }
                    recognizedBlock(translatedText)
                }
            }
            HStack {
                Button(L10n.tr("copy.original")) { store.copyText() }
                Spacer()
                Picker(L10n.tr("translate.to"), selection: $targetLanguageIdentifier) {
                    Text(verbatim: "简体中文").tag("zh-Hans")
                    Text(verbatim: "繁體中文").tag("zh-Hant")
                    Text("English").tag("en")
                    Text("日本語").tag("ja")
                    Text("한국어").tag("ko")
                    Text("Français").tag("fr")
                    Text("Deutsch").tag("de")
                    Text("Español").tag("es")
                }.fixedSize()
                Button(L10n.tr("translate")) {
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
                    ToolEmptyState(title: L10n.tr("no.pinned.images"), symbol: "photo.stack", message: L10n.tr("in.the.preview.choose.more.pin.image.to"))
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
                                    Button(L10n.tr("show.pin")) { store.showPinned(item) }
                                    Button(L10n.tr("show.in.finder")) { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                                    Divider()
                                    Button(L10n.tr("delete"), role: .destructive) { store.removePin(item.url) }
                                }
                            }
                        }
                        .padding(18)
                    }
                }
            }
            .navigationTitle(L10n.tr("pinned.images"))
            .toolbar { Button(L10n.tr("done")) { dismiss() } }
        }
    }
}
