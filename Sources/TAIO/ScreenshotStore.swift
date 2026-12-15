import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import Vision

struct ScreenshotPinItem: Identifiable {
    let id: URL
    let url: URL
    let createdAt: Date
}

@MainActor
final class ScreenshotStore: ObservableObject {
    @Published private(set) var copied = false
    @Published private(set) var latestURL: URL?
    @Published private(set) var image: NSImage?
    @Published private(set) var recognizedText = ""
    @Published private(set) var isRecognizing = false
    @Published var shellStyle: ScreenshotShellStyle = .none
    @Published var errorMessage: String?
    @Published private(set) var pinLibrary: [ScreenshotPinItem] = []

    private let pinController = ScreenshotPinController()
    private var baseImage: NSImage?
    private var recognitionTask: Task<Void, Never>?
    @Published private(set) var imageRevision = UUID()

    init(loadPins: Bool = true) {
        if loadPins { loadPinLibrary() }
    }

    @discardableResult
    func finish(_ image: CGImage, saving: Bool, directory: URL?, pasteboard: NSPasteboard = .general) async throws -> URL? {
        acceptInMemory(image)
        let revision = imageRevision
        let data = try await BackgroundWork.run {
            guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                throw CaptureError.message(L10n.tr("png.failed.screenshot.kept.in.preview"))
            }
            return png
        }
        let saved = try await ScreenshotExport.deliver(data, saving: saving, directory: directory,
                                                       prefix: "Screenshot", pasteboard: pasteboard)
        if imageRevision == revision { latestURL = saved; copied = !saving }
        return saved
    }

    func acceptInMemory(_ cgImage: CGImage, savedURL: URL? = nil, copied: Bool = false) {
        self.copied = copied
        invalidateRecognition()
        let result = NSImage(cgImage: cgImage, size: .zero)
        latestURL = savedURL; image = result; baseImage = result; shellStyle = .none; recognizedText = ""
    }

    func releasePreview() {
        invalidateRecognition()
        image = nil
        baseImage = nil
        latestURL = nil
        copied = false
        recognizedText = ""
        shellStyle = .none
    }

    private func invalidateRecognition() {
        imageRevision = UUID()
        recognitionTask?.cancel()
        recognitionTask = nil
        isRecognizing = false
    }

    func recognizeText() {
        guard let cgImage = image?.cgImage(forProposedRect: nil, context: nil, hints: nil), !isRecognizing else { return }
        let revision = imageRevision
        isRecognizing = true
        recognitionTask = Task {
            do {
                let text = try await BackgroundWork.run {
                    let request = VNRecognizeTextRequest()
                    request.recognitionLevel = .accurate
                    request.usesLanguageCorrection = true
                    let supported = try request.supportedRecognitionLanguages()
                    let preferred = ["ja": "ja-JP", "ko": "ko-KR", "en": "en-US"][L10n.current.language]
                        ?? L10n.current.language
                    let candidates = [preferred, "zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR"]
                    var seen = Set<String>()
                    let languages = candidates.filter { supported.contains($0) && seen.insert($0).inserted }
                    if !languages.isEmpty { request.recognitionLanguages = languages }
                    try VNImageRequestHandler(cgImage: cgImage).perform([request])
                    return request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n") ?? ""
                }
                guard imageRevision == revision, !Task.isCancelled else { return }
                recognizedText = text
            } catch is CancellationError { }
            catch {
                guard imageRevision == revision else { return }
                errorMessage = error.localizedDescription
            }
            guard imageRevision == revision else { return }
            isRecognizing = false
            recognitionTask = nil
        }
    }

    func copyImage() {
        guard let image else { return }
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.writeObjects([image])
        if !copied { errorMessage = L10n.tr("cannot.copy.image.retry") }
    }

    func copyText() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(recognizedText, forType: .string)
    }

    func saveAs() {
        guard let cgImage = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = latestURL?.lastPathComponent ?? "Screenshot.png"
        panel.allowedContentTypes = [.png]
        panel.prompt = L10n.tr("save")
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let revision = imageRevision
        Task {
            do {
                try await BackgroundWork.run {
                    guard let data = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
                    try data.write(to: destination, options: .atomic)
                }
                if imageRevision == revision { latestURL = destination }
            } catch { errorMessage = error.localizedDescription }
        }
    }

    func annotateInPreview() {
        guard let latestURL else { errorMessage = L10n.tr("save.before.opening.in.another.app"); return }
        NSWorkspace.shared.open(latestURL)
    }

    func openWithApplication() {
        guard let latestURL else { errorMessage = L10n.tr("save.before.opening.in.another.app"); return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType("com.apple.application-bundle")!]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.prompt = L10n.tr("open.screenshot")
        guard panel.runModal() == .OK, let application = panel.url else { return }
        NSWorkspace.shared.open([latestURL], withApplicationAt: application, configuration: .init()) { [weak self] _, error in
            Task { @MainActor in self?.errorMessage = error?.localizedDescription }
        }
    }

    func applyEditedImage(_ image: NSImage) {
        baseImage = image
        shellStyle = .none
        writeImage(image)
    }

    func applyShell(_ style: ScreenshotShellStyle) {
        guard let baseImage, let rendered = ScreenshotShellRenderer.render(baseImage, style: style) else { return }
        shellStyle = style
        writeImage(rendered)
    }

    func resetShell() {
        guard let baseImage else { return }
        shellStyle = .none
        writeImage(baseImage)
    }

    private func writeImage(_ image: NSImage) {
        copied = false
        guard let latestURL else {
            invalidateRecognition(); self.image = image; recognizedText = ""
            return
        }
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let data = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]) else {
            errorMessage = L10n.tr("cannot.render.edited.image")
            return
        }
        do {
            try data.write(to: latestURL, options: .atomic)
            invalidateRecognition()
            self.image = image
            recognizedText = ""
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func pin() {
        guard let image else { return }
        do {
            let folder = try pinFolder()
            let url: URL
            if let latestURL, latestURL.deletingLastPathComponent() == folder {
                url = latestURL
            } else {
                url = folder.appending(path: "Pin-\(UUID().uuidString).png")
                guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      let data = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]) else { return }
                try data.write(to: url, options: .atomic)
            }
            if !pinLibrary.contains(where: { $0.url == url }) {
                pinLibrary.insert(ScreenshotPinItem(id: url, url: url, createdAt: Date()), at: 0)
            }
            pinController.show(image: image, url: url, onDelete: { [weak self] in self?.removePin(url) })
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func showPinned(_ item: ScreenshotPinItem) {
        guard let image = NSImage(contentsOf: item.url) else { return }
        pinController.show(image: image, url: item.url, onDelete: { [weak self] in self?.removePin(item.url) })
    }

    func removePin(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        pinLibrary.removeAll { $0.url == url }
    }

    private func loadPinLibrary() {
        guard let folder = try? pinFolder(),
              let urls = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles]) else { return }
        pinLibrary = urls
            .filter { $0.pathExtension.lowercased() == "png" }
            .map { url in
                let date = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                return ScreenshotPinItem(id: url, url: url, createdAt: date)
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    private func pinFolder() throws -> URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "TAIO/Pins", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}

@MainActor
private final class ScreenshotPinController: NSObject, NSWindowDelegate {
    private var panels: [ScreenshotPinPanel] = []

    func show(image: NSImage, url: URL, onDelete: @escaping () -> Void) {
        let size = image.size
        let scale = min(1, min(720 / max(size.width, 1), 520 / max(size.height, 1)))
        let panel = ScreenshotPinPanel(
            contentRect: NSRect(x: 0, y: 0, width: max(180, size.width * scale), height: max(120, size.height * scale)),
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.contentView = ScreenshotPinImageView(image: image, url: url, onDelete: onDelete)
        panel.center()
        panel.orderFrontRegardless()
        panels.append(panel)
    }

    func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? ScreenshotPinPanel else { return }
        panels.removeAll { $0 === panel }
    }
}

private final class ScreenshotPinPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private final class ScreenshotPinImageView: NSView {
    let image: NSImage
    let url: URL
    let onDelete: () -> Void
    private var zoom: CGFloat = 1
    private var opacity: CGFloat = 1

    init(image: NSImage, url: URL, onDelete: @escaping () -> Void) {
        self.image = image
        self.url = url
        self.onDelete = onDelete
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.92).cgColor
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        image.draw(in: bounds.insetBy(dx: 8, dy: 8), from: .zero, operation: .sourceOver, fraction: opacity, respectFlipped: false, hints: [.interpolation: NSImageInterpolation.high])
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { close() }
    }

    override func scrollWheel(with event: NSEvent) {
        zoom = min(3, max(0.35, zoom + event.scrollingDeltaY * 0.01))
        let base = window?.frame.size ?? bounds.size
        window?.setContentSize(NSSize(width: max(160, base.width * (1 + event.scrollingDeltaY * 0.01)), height: max(100, base.height * (1 + event.scrollingDeltaY * 0.01))))
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        let opacityMenu = NSMenuItem(title: L10n.tr("opacity"), action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for value in [100, 75, 50, 25] {
            let item = NSMenuItem(title: "\(value)%", action: #selector(setOpacity(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = CGFloat(value) / 100
            submenu.addItem(item)
        }
        opacityMenu.submenu = submenu
        menu.addItem(opacityMenu)
        menu.addItem(NSMenuItem(title: L10n.tr("copy.image"), action: #selector(copyImage), keyEquivalent: ""))
        menu.items.last?.target = self
        menu.addItem(NSMenuItem(title: L10n.tr("show.in.finder"), action: #selector(reveal), keyEquivalent: ""))
        menu.items.last?.target = self
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: L10n.tr("delete.pin"), action: #selector(deletePin), keyEquivalent: ""))
        menu.items.last?.target = self
        menu.addItem(NSMenuItem(title: L10n.tr("close"), action: #selector(close), keyEquivalent: ""))
        menu.items.last?.target = self
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func setOpacity(_ sender: NSMenuItem) {
        opacity = sender.representedObject as? CGFloat ?? 1
        alphaValue = opacity
        needsDisplay = true
    }

    @objc private func copyImage() {
        NSPasteboard.general.clearContents()
        if !NSPasteboard.general.writeObjects([image]) { NSSound.beep() }
    }

    @objc private func reveal() { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    @objc private func deletePin() { onDelete(); window?.close() }
    @objc private func close() { window?.close() }
}
