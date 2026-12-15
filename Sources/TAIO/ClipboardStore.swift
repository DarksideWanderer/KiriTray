import AppKit
import ApplicationServices
import Foundation
import CryptoKit
import os
import SwiftUI
import Carbon

enum ClipboardHotkeyEvent {
    static let signature: OSType = 0x54414350
    static let id: UInt32 = 1
    static func matches(_ event: EventRef) -> Bool {
        guard GetEventClass(event) == OSType(kEventClassKeyboard),
              GetEventKind(event) == UInt32(kEventHotKeyPressed) else { return false }
        var identifier = EventHotKeyID()
        return GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                 nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier) == noErr &&
            identifier.signature == signature && identifier.id == id
    }
}

enum ClipboardKind: String, Codable, CaseIterable {
    case text, image, files

    var title: String {
        switch self { case .text: L10n.tr("text"); case .image: L10n.tr("images"); case .files: L10n.tr("files") }
    }

    var symbol: String {
        switch self { case .text: "text.alignleft"; case .image: "photo"; case .files: "doc.on.doc" }
    }
}

struct ClipboardItem: Identifiable, Codable, Equatable {
    let id: UUID
    let createdAt: Date
    let kind: ClipboardKind
    var text: String?
    var filePaths: [String]?
    var mediaFileName: String?
    var isFavorite: Bool
    var contentHash: String? = nil


    func hasSameContent(as other: ClipboardItem) -> Bool {
        guard kind == other.kind else { return false }
        switch kind {
        case .text: return text == other.text
        case .files: return filePaths == other.filePaths
        case .image:
            if let contentHash, let otherHash = other.contentHash { return contentHash == otherHash }
            return mediaFileName != nil && mediaFileName == other.mediaFileName
        }
    }

    var summary: String {
        switch kind {
        case .text:
            text?.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces) ?? L10n.tr("empty.text")
        case .image: L10n.tr("image", "\(createdAt.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(L10n.current.locale)))")
        case .files:
            filePaths?.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: "、") ?? L10n.tr("files")
        }
    }
}

struct ClipboardPhrase: Identifiable, Codable, Equatable {
    let id: UUID
    var title: String
    var content: String
    let createdAt: Date
}

enum ClipboardPanelLayout: String, CaseIterable, Codable, Identifiable {
    case vertical
    case horizontal

    var id: String { rawValue }
    var title: String { self == .vertical ? L10n.tr("vertical") : L10n.tr("horizontal") }
}

@MainActor
final class ClipboardStore: ObservableObject {
    @Published private(set) var items: [ClipboardItem] = []
    @Published private(set) var stackItems: [ClipboardItem] = []
    @Published private(set) var phrases: [ClipboardPhrase] = []
    @Published var isMonitoring: Bool {
        didSet {
            guard oldValue != isMonitoring else { return }
            defaults.set(isMonitoring, forKey: "clipboard.monitoring")
            // A value copied during a pause must not become the first history item on resume.
            if isMonitoring { lastChangeCount = pasteboard.changeCount }
            updatePolling()
        }
    }
    @Published var historyLimit: Int {
        didSet {
            defaults.set(historyLimit, forKey: "clipboard.limit")
            trimAndSave()
        }
    }
    @Published var ignoresDuplicates: Bool {
        didSet { defaults.set(ignoresDuplicates, forKey: "clipboard.ignoreDuplicates") }
    }
    @Published var stackMode = false
    @Published var autoPaste: Bool {
        didSet { defaults.set(autoPaste, forKey: "clipboard.autoPaste") }
    }
    @Published var panelLayout: ClipboardPanelLayout {
        didSet { defaults.set(panelLayout.rawValue, forKey: "clipboard.panelLayout") }
    }
    @Published var retentionDays: Int {
        didSet {
            defaults.set(retentionDays, forKey: "clipboard.retentionDays")
            applyRetentionPolicy()
        }
    }
    @Published var excludedBundleIdentifiers: Set<String> {
        didSet { defaults.set(Array(excludedBundleIdentifiers).sorted(), forKey: "clipboard.excludedBundleIdentifiers") }
    }
    @Published private(set) var isQuickPanelVisible = false
    @Published private(set) var quickPanelShortcutStatus = L10n.tr("v.unregistered")
    @Published private(set) var quickPanelShortcutPressCount = 0
    @Published var errorMessage: String?

    private let writes = DispatchQueue(label: "TAIO.clipboard.index", qos: .utility)
    // Only pasteboard access and publishing the result require the main actor.
    // One serial worker preserves copy order even when TIFF conversion is slow.
    private struct Delivery: Sendable {
        let result: Result<ClipboardItem, Error>
        let stack: Bool
        let revision: UUID
    }
    private let ready = OSAllocatedUnfairLock(initialState: [Delivery]())
    private var inFlight = 0
    private var stackRevision = UUID()
    private var historyRevision = UUID()
    private var quickTarget: pid_t?
    private let pasteboard: NSPasteboard
    private let defaults: UserDefaults
    private var lastChangeCount: Int
    private var timer: Timer?
    private let automaticPolling: Bool
    var isPolling: Bool { timer?.isValid == true }
    private let rootURL: URL
    private let mediaURL: URL
    private let indexURL: URL
    private let phrasesURL: URL
    private var quickPanelController: ClipboardQuickPanelController?
    private var quickPanelHotkey: EventHotKeyRef?
    private var quickPanelHotkeyHandler: EventHandlerRef?

    init(storageURL: URL? = nil, pasteboard: NSPasteboard = .general, defaults: UserDefaults = .standard,
         startMonitoring: Bool = true, registerQuickPanel: Bool = true) {
        self.pasteboard = pasteboard
        automaticPolling = startMonitoring
        self.defaults = defaults
        isMonitoring = defaults.object(forKey: "clipboard.monitoring") as? Bool ?? true
        historyLimit = max(0, defaults.object(forKey: "clipboard.limit") as? Int ?? 300)
        ignoresDuplicates = defaults.object(forKey: "clipboard.ignoreDuplicates") as? Bool ?? true
        autoPaste = defaults.object(forKey: "clipboard.autoPaste") as? Bool ?? false
        panelLayout = ClipboardPanelLayout(rawValue: defaults.string(forKey: "clipboard.panelLayout") ?? "") ?? .vertical
        retentionDays = defaults.object(forKey: "clipboard.retentionDays") as? Int ?? 0
        excludedBundleIdentifiers = Set(defaults.stringArray(forKey: "clipboard.excludedBundleIdentifiers") ?? Self.defaultExcludedBundleIdentifiers)
        lastChangeCount = pasteboard.changeCount

        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        rootURL = storageURL ?? support.appending(path: "TAIO/Clipboard", directoryHint: .isDirectory)
        mediaURL = rootURL.appending(path: "Media", directoryHint: .isDirectory)
        indexURL = rootURL.appending(path: "history.json")
        phrasesURL = rootURL.appending(path: "phrases.json")
        try? FileManager.default.createDirectory(at: mediaURL, withIntermediateDirectories: true)
        load()
        applyRetentionPolicy()
        updatePolling()
        if startMonitoring && registerQuickPanel { startQuickPanelMonitoring() }
    }

    private func updatePolling() {
        timer?.invalidate()
        timer = nil
        guard automaticPolling, isMonitoring else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.65, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer?.tolerance = 0.04
    }

    deinit {
        timer?.invalidate()
        if let quickPanelHotkey { UnregisterEventHotKey(quickPanelHotkey) }
        if let quickPanelHotkeyHandler { RemoveEventHandler(quickPanelHotkeyHandler) }
    }

    func poll() {
        if inFlight > 0 { publishReady() }
        guard isMonitoring, inFlight < 2, pasteboard.changeCount != lastChangeCount else { return }
        lastChangeCount = pasteboard.changeCount
        if let bundleIdentifier = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
           excludedBundleIdentifiers.contains(bundleIdentifier) {
            return
        }
        captureCurrentPasteboard()
    }

    @discardableResult
    func restore(_ item: ClipboardItem, plainText: Bool = false, autoPasteAfterDelay: Bool = false) -> Bool {
        // Validate file-backed content before replacing the user's current clipboard.
        let restoredImage: NSImage?
        if item.kind == .image {
            guard let name = item.mediaFileName, Self.validMedia(name),
                  let image = NSImage(contentsOf: mediaURL.appending(path: name)) else {
                errorMessage = L10n.tr("image.missing.clipboard.unchanged")
                return false
            }
            restoredImage = image
        } else { restoredImage = nil }
        pasteboard.clearContents()
        switch item.kind {
        case .text:
            pasteboard.setString(item.text ?? "", forType: .string)
        case .image:
            if let restoredImage { pasteboard.writeObjects([restoredImage]) }
        case .files:
            let urls = (item.filePaths ?? []).map { NSURL(fileURLWithPath: $0) }
            pasteboard.writeObjects(urls)
        }
        lastChangeCount = pasteboard.changeCount
        if autoPasteAfterDelay, autoPaste { pasteToFrontmostApplication() }
        return true
    }

    @discardableResult
    func addPhrase(title: String, content: String, replacing id: UUID? = nil) -> UUID? {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty, !cleanContent.isEmpty else { return nil }
        let key = id ?? UUID()
        if let id {
            guard let index = phrases.firstIndex(where: { $0.id == id }) else { return nil }
            phrases[index] = ClipboardPhrase(id: id, title: cleanTitle, content: cleanContent, createdAt: phrases[index].createdAt)
        } else {
            phrases.insert(ClipboardPhrase(id: key, title: cleanTitle, content: cleanContent, createdAt: Date()), at: 0)
        }
        savePhrases()
        return key
    }

    func deletePhrase(_ phrase: ClipboardPhrase) {
        phrases.removeAll { $0.id == phrase.id }
        savePhrases()
    }

    func copyPhrase(_ phrase: ClipboardPhrase) {
        pasteboard.clearContents()
        pasteboard.setString(phrase.content, forType: .string)
        lastChangeCount = pasteboard.changeCount
        if autoPaste { pasteToFrontmostApplication() }
    }

    func clearStack() {
        stackRevision = UUID()
        let removed = stackItems
        stackItems.removeAll()
        removeMedia(for: removed)
    }

    func pasteNextStackItem() {
        guard let item = stackItems.first else { return }
        if restore(item) {
            stackItems.removeFirst()
            removeMedia(for: [item])
        }
    }

    func removeFromStack(_ item: ClipboardItem) {
        stackItems.removeAll { $0.id == item.id }
        removeMedia(for: [item])
    }

    func toggleQuickPanel() {
        isQuickPanelVisible ? hideQuickPanel() : showQuickPanel()
    }

    func showQuickPanel() {
        quickTarget = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if quickPanelController == nil {
            quickPanelController = ClipboardQuickPanelController(store: self)
        }
        quickPanelController?.show()
        isQuickPanelVisible = true
    }

    func hideQuickPanel() {
        quickTarget = nil
        quickPanelController?.hide()
        isQuickPanelVisible = false
    }

    func chooseFromQuickPanel(_ item: ClipboardItem, plainText: Bool = false) {
        restore(item, plainText: plainText, autoPasteAfterDelay: true)
        hideQuickPanel()
    }

    func toggleFavorite(_ item: ClipboardItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index].isFavorite.toggle()
        trimAndSave()
    }

    func delete(_ item: ClipboardItem) {
        items.removeAll { $0.id == item.id }
        save(removing: [item])
    }

    func clearNonFavorites() {
        historyRevision = UUID()
        let removed = items.filter { !$0.isFavorite }
        items.removeAll { !$0.isFavorite }
        save(removing: removed)
    }

    func previewURL(for item: ClipboardItem) -> URL? {
        guard let name = item.mediaFileName, Self.validMedia(name) else { return nil }
        return mediaURL.appending(path: name)
    }

    private func captureCurrentPasteboard() {
        let now = Date()
        let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
        if !urls.isEmpty, urls.allSatisfy(\.isFileURL) {
            deliver(ClipboardItem(id: UUID(), createdAt: now, kind: .files, filePaths: urls.map(\.path), isFavorite: false))
            return
        }
        if let address = pasteboard.string(forType: .URL), !address.isEmpty {
            let text = urls.count > 1 ? urls.map(\.absoluteString).joined(separator: "\n") : address
            deliver(ClipboardItem(id: UUID(), createdAt: now, kind: .text, text: text, isFavorite: false))
            return
        }
        let images: [NSPasteboard.PasteboardType] = [.png, .tiff, .init("public.jpeg"), .init("public.heic"), .init("com.compuserve.gif")]
        if let type = pasteboard.availableType(from: images), let data = pasteboard.data(forType: type) {
            guard pasteboard.changeCount == lastChangeCount else { return }
            enqueue { [mediaURL] in
                guard let input = CGImageSourceCreateWithData(data as CFData, nil),
                      CGImageSourceGetStatus(input) == .statusComplete,
                      CGImageSourceGetCount(input) > 0 else { throw CocoaError(.fileReadCorruptFile) }
                let png: Data
                if CGImageSourceGetType(input) as String? == "public.png" {
                    png = data
                } else {
                    let output = NSMutableData()
                    guard let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    CGImageDestinationAddImageFromSource(destination, input, 0, nil)
                    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
                    png = output as Data
                }
                let id = UUID()
                let name = id.uuidString + ".png"
                let hash = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
                try png.write(to: mediaURL.appending(path: name), options: .atomic)
                return ClipboardItem(id: id, createdAt: now, kind: .image, mediaFileName: name,
                                     isFavorite: false, contentHash: hash)
            }
            return
        }
        if let text = pasteboard.string(forType: .string), !text.isEmpty {
            deliver(ClipboardItem(id: UUID(), createdAt: now, kind: .text, text: text, isFavorite: false))
        }
    }

    private func deliver(_ item: ClipboardItem) {
        guard pasteboard.changeCount == lastChangeCount else { return }
        if inFlight == 0 { insert(item, stack: stackMode) }
        else { enqueue { item } }
    }

    private func enqueue(_ work: @escaping @Sendable () throws -> ClipboardItem) {
        let stack = stackMode
        let revision = stack ? stackRevision : historyRevision
        inFlight += 1
        writes.async { [weak self, ready] in
            let result = autoreleasepool { Result { try work() } }
            ready.withLock { $0.append(Delivery(result: result, stack: stack, revision: revision)) }
            DispatchQueue.main.async { [weak self] in self?.publishReady() }
        }
    }

    private func publishReady() {
        let batch = ready.withLock { queue in
            let result = queue
            queue.removeAll()
            return result
        }
        inFlight -= batch.count
        for delivery in batch {
            let valid = delivery.revision == (delivery.stack ? stackRevision : historyRevision)
            switch delivery.result {
            case .success(let item):
                if !valid || !insert(item, stack: delivery.stack) { removeMedia(for: [item]) }
            case .failure(let error):
                if valid { errorMessage = L10n.tr("cannot.save.image", "\(error.localizedDescription)") }
            }
        }
    }

    @discardableResult
    private func insert(_ item: ClipboardItem, stack: Bool) -> Bool {
        if stack {
            stackItems.append(item)
            return true
        }
        if ignoresDuplicates, let first = items.first, first.hasSameContent(as: item) { return false }
        items.insert(item, at: 0)
        trimAndSave()
        return true
    }

    private func trimAndSave() {
        let cutoff = retentionDays > 0
            ? Calendar.current.date(byAdding: .day, value: -retentionDays, to: Date()) : nil
        var remaining = max(0, historyLimit)
        let removed = items.filter { item in
            if item.isFavorite { return false }
            if let cutoff, item.createdAt < cutoff { return true }
            guard remaining > 0 else { return true }
            remaining -= 1
            return false
        }
        let removedIDs = Set(removed.map(\.id))
        items.removeAll { removedIDs.contains($0.id) }
        save(removing: removed)
    }

    private func removeMedia(for removed: [ClipboardItem]) {
        let referenced = Set((items + stackItems).compactMap(\.mediaFileName))
        for name in Set(removed.compactMap(\.mediaFileName)) where !referenced.contains(name) && Self.validMedia(name) {
            try? FileManager.default.removeItem(at: mediaURL.appending(path: name))
        }
    }

    private func load() {
        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? JSONDecoder().decode([ClipboardItem].self, from: data) {
            items = decoded
        }
        if let phraseData = try? Data(contentsOf: phrasesURL),
           let decodedPhrases = try? JSONDecoder().decode([ClipboardPhrase].self, from: phraseData) {
            phrases = decodedPhrases
        }
    }

    private func save(removing removed: [ClipboardItem] = []) {
        let snapshot = items
        let referenced = Set((items + stackItems).compactMap(\.mediaFileName))
        let unused = Set(removed.compactMap(\.mediaFileName)).subtracting(referenced)
        writes.async { [weak self, indexURL, mediaURL] in
            do {
                try JSONEncoder().encode(snapshot).write(to: indexURL, options: .atomic)
                // Preserve files referenced by the old index until commit.
                for name in unused where Self.validMedia(name) {
                    try? FileManager.default.removeItem(at: mediaURL.appending(path: name))
                }
            } catch {
                let message = L10n.tr("cannot.save.clipboard.history", "\(error.localizedDescription)")
                DispatchQueue.main.async { [weak self] in self?.errorMessage = message }
            }
        }
    }

    nonisolated private static func validMedia(_ name: String) -> Bool {
        name.hasSuffix(".png") && !name.contains("/") && name.count > 4
    }

    private func savePhrases() {
        writes.async { [weak self, phrases, phrasesURL] in
            do { try JSONEncoder().encode(phrases).write(to: phrasesURL, options: .atomic) }
            catch {
                let message = L10n.tr("cannot.save.snippet", "\(error.localizedDescription)")
                DispatchQueue.main.async { [weak self] in self?.errorMessage = message }
            }
        }
    }

    func flushWrites() {
        // On quit the main run loop may no longer deliver completion blocks.
        if inFlight > 0 {
            writes.sync {}
            publishReady()
        }
        writes.sync {}
    }

    private func applyRetentionPolicy() {
        // Do not rewrite a loaded index unless a retention setting requires it.
        guard retentionDays > 0 else { return }
        trimAndSave()
    }

    private func pasteToFrontmostApplication() {
        let pid = isQuickPanelVisible ? quickTarget : NSWorkspace.shared.frontmostApplication?.processIdentifier
        let count = pasteboard.changeCount
        guard let pid, pid != getpid(), AXIsProcessTrusted() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, self.autoPaste, !self.isQuickPanelVisible,
                  Self.canPaste(target: pid, frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                                expectedCount: count, currentCount: self.pasteboard.changeCount),
                  let source = CGEventSource(stateID: .privateState),
                  let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false) else { return }
            down.flags = .maskCommand
            up.flags = .maskCommand
            down.postToPid(pid)
            up.postToPid(pid)
        }
    }

    nonisolated static func canPaste(target: pid_t, frontmost: pid_t?, expectedCount: Int, currentCount: Int) -> Bool {
        target > 0 && target != getpid() && target == frontmost && expectedCount == currentCount
    }

    private func startQuickPanelMonitoring() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context, ClipboardHotkeyEvent.matches(event) else { return OSStatus(eventNotHandledErr) }
            let store = Unmanaged<ClipboardStore>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in
                store.quickPanelShortcutPressCount += 1
                store.toggleQuickPanel()
            }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &quickPanelHotkeyHandler)
        guard installed == noErr else {
            quickPanelShortcutStatus = L10n.tr("clipboard.shortcut.registration.failed", "\(installed)")
            errorMessage = quickPanelShortcutStatus + L10n.tr("open.the.clipboard.from.the.main.window")
            return
        }
        let registered = RegisterEventHotKey(UInt32(kVK_ANSI_V), UInt32(cmdKey | optionKey),
            EventHotKeyID(signature: ClipboardHotkeyEvent.signature, id: ClipboardHotkeyEvent.id),
            GetApplicationEventTarget(), 0, &quickPanelHotkey)
        if registered != noErr || quickPanelHotkey == nil {
            if let quickPanelHotkeyHandler { RemoveEventHandler(quickPanelHotkeyHandler) }
            quickPanelHotkeyHandler = nil
            if let quickPanelHotkey { UnregisterEventHotKey(quickPanelHotkey) }
            quickPanelHotkey = nil
            quickPanelShortcutStatus = L10n.tr("v.unavailable.or.denied", "\(registered)")
            errorMessage = quickPanelShortcutStatus + L10n.tr("open.the.clipboard.from.the.main.window")
        } else {
            quickPanelShortcutStatus = L10n.tr("v.registered")
        }
    }

    private static let defaultExcludedBundleIdentifiers = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "com.dashlane.Dashlane",
        "com.lastpass.LastPass",
        "com.apple.keychainaccess",
        "com.apple.Passwords"
    ]
}

@MainActor
private final class ClipboardQuickPanelController: NSObject, NSWindowDelegate {
    weak var store: ClipboardStore?
    private var panel: NSPanel?

    init(store: ClipboardStore) {
        self.store = store
    }

    func show() {
        guard let store else { return }
        if panel == nil {
            let size = store.panelLayout == .vertical ? NSSize(width: 420, height: 540) : NSSize(width: 720, height: 320)
            let panel = NSPanel(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.standardWindowButton(.closeButton)?.isHidden = true
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            panel.contentView = NSHostingView(rootView: ClipboardQuickPanelView(store: store))
            self.panel = panel
        }
        panel?.setContentSize(store.panelLayout == .vertical ? NSSize(width: 420, height: 540) : NSSize(width: 720, height: 320))
        panel?.center()
        panel?.makeKeyAndOrderFront(nil)
    }

    func hide() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }
    func windowWillClose(_ notification: Notification) { store?.hideQuickPanel() }
}

private struct ClipboardQuickPanelView: View {
    @ObservedObject var store: ClipboardStore
    @State private var search = ""

    private var filtered: [ClipboardItem] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return Array(store.items.prefix(50)) }
        return store.items.filter { $0.summary.localizedCaseInsensitiveContains(query) }.prefix(50).map { $0 }
    }

    var body: some View {
        VStack(spacing: 0) {
            QuickSearchHeader(symbol: "clipboard", prompt: L10n.tr("search.clipboard"), query: $search, close: store.hideQuickPanel) {
                EmptyView()
            }
            Divider()
            if filtered.isEmpty {
                ToolEmptyState(title: search.isEmpty ? L10n.tr("no.clipboard.history") : L10n.tr("no.matching.entries"), symbol: "clipboard",
                               message: search.isEmpty ? (store.isMonitoring ? L10n.tr("copy.something.to.find.it.here") : L10n.tr("history.paused")) : L10n.tr("try.another.keyword"))
            } else if store.panelLayout == .horizontal {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 12) {
                        ForEach(filtered) { item in quickCard(item) }
                    }
                    .padding(14)
                }
            } else {
                List(filtered) { item in
                    HStack {
                        Image(systemName: item.kind.symbol)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.summary).lineLimit(2)
                            Text(item.createdAt, style: .relative).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if item.isFavorite { Image(systemName: "pin.fill").foregroundStyle(.orange) }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { store.chooseFromQuickPanel(item, plainText: item.kind == .text) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onExitCommand { store.hideQuickPanel() }
    }

    private func quickCard(_ item: ClipboardItem) -> some View {
        Button {
            store.chooseFromQuickPanel(item, plainText: item.kind == .text)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                ToolGlyph(symbol: item.kind.symbol, size: 26)
                Text(item.summary).lineLimit(4).multilineTextAlignment(.leading)
                Spacer()
                Text(item.createdAt, style: .relative).font(.caption2).foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(width: 170, height: 150, alignment: .topLeading)
            .toolSurface()
        }
        .buttonStyle(.plain)
    }
}
