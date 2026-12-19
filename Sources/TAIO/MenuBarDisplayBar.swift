import AppKit
import SwiftUI

@MainActor
final class MenuBarDisplayBarController: NSObject, NSWindowDelegate {
    private weak var store: MenuBarManagerStore?
    private(set) var panel: MenuBarDisplayPanel?

    init(store: MenuBarManagerStore) {
        self.store = store
    }

    func show(position: MenuBarDisplayBarPosition) {
        guard let store else { return }
        if panel == nil {
            let panel = MenuBarDisplayPanel(
                contentRect: .zero,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = .screenSaver
            panel.title = L10n.tr("taio.hidden.icons")
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            let content = NSHostingView(rootView: MenuBarDisplayBarView(store: store)
                .onHover { [weak panel] inside in
                    panel?.scheduleDismiss(after: store.autoHideDelay, pointer: inside ? .inside : .outside)
                }
                .onExitCommand { [weak panel] in panel?.close() })
            content.sizingOptions = []
            panel.contentView = content
            self.panel = panel
        }
        reposition(position: position)
        panel?.makeKeyAndOrderFront(nil)
        panel?.scheduleDismiss(after: store.autoHideDelay)
    }

    func hide() {
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel?.cancelDismissal()
        panel = nil
    }

    func reposition(position: MenuBarDisplayBarPosition, keepAnchor: Bool = false) {
        guard let panel, let store else { return }
        let mouse = NSEvent.mouseLocation
        let target = keepAnchor ? panel.screen : NSScreen.screens.first { $0.frame.contains(mouse) }
        guard let screen = target ?? NSScreen.main else { return }
        panel.appearance = NSAppearance(named: store.aggregationUsesDarkBackground ? .darkAqua : .aqua)
        let frame = store.iconStrip.panelFrame(in: screen.visibleFrame, position: position,
                                              anchor: keepAnchor ? panel.frame.midX : mouse.x)
        if frame != panel.frame { panel.setFrame(frame, display: true) }
    }

    func windowWillClose(_ notification: Notification) { store?.hideAggregationPanel() }
}

final class MenuBarDisplayPanel: NSPanel {
    static let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    override var canBecomeKey: Bool { true }

    private var dismissTask: Task<Void, Never>?

    func cancelDismissal() {
        dismissTask?.cancel()
        dismissTask = nil
    }

    enum Pointer { case waiting, inside, outside }

    func scheduleDismiss(after timeout: TimeInterval, pointer: Pointer = .waiting) {
        cancelDismissal()
        guard timeout > 0, pointer != .inside else { return }
        // Allow time to reach the strip, then tolerate short trips across its edge.
        let delay: Duration = pointer == .outside ? .milliseconds(300) : .seconds(timeout)
        dismissTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, !Task.isCancelled, !self.frame.contains(NSEvent.mouseLocation) else { return }
            self.close()
        }
    }

    func shouldDismiss(for event: NSEvent, toggle: NSWindow?) -> Bool {
        guard Self.clicks.contains(.init(type: event.type)) else { return false }
        guard let window = event.window else { return !frame.contains(event.locationInWindow) }
        // The status button already toggles on mouse-up. Closing on mouse-down
        // would immediately reopen the strip on the same click.
        if window === toggle && event.type == .leftMouseDown { return false }
        return window !== self && window.parent !== self && window.sheetParent !== self
    }
}

private extension MenuBarManagerStore {
    var iconStrip: MenuBarIconStrip {
        MenuBarIconStrip(items: aggregateItems, images: itemImages, fallbackIcon: applicationIcon,
                         activate: activate, inventory: items)
    }
}

private struct MenuBarDisplayBarView: View {
    @ObservedObject var store: MenuBarManagerStore

    var body: some View { store.iconStrip }
}

struct MenuBarIconStrip: View {
    let items: [ManagedMenuBarItem]
    let images: [String: NSImage]
    let fallbackIcon: (ManagedMenuBarItem) -> NSImage?
    let activate: (ManagedMenuBarItem) -> Void
    var inventory: [ManagedMenuBarItem]? = nil

    private let inset: CGFloat = 5
    private let spacing: CGFloat = 2
    private var rowHeight: CGFloat {
        max(34, ceil(items.compactMap { images[$0.id]?.size.height }.max() ?? 0) + 8)
    }

    private func buttonWidth(_ item: ManagedMenuBarItem) -> CGFloat {
        max(28, ceil(item.size?.width ?? 0), ceil(images[item.id]?.size.width ?? 0) + 6)
    }

    func panelFrame(in visibleFrame: CGRect, position: MenuBarDisplayBarPosition, anchor: CGFloat) -> CGRect {
        let contentWidth: CGFloat
        if items.isEmpty {
            let text = L10n.tr("no.hidden.icons") as NSString
            contentWidth = ceil(text.size(withAttributes: [.font: NSFont.preferredFont(forTextStyle: .caption1)]).width) + 12
        } else {
            contentWidth = items.reduce(0) { $0 + buttonWidth($1) } + CGFloat(items.count - 1) * spacing
        }
        let bounds = visibleFrame.insetBy(dx: 12, dy: 6)
        let width = min(contentWidth + 2 * inset, bounds.width)
        let height = rowHeight
        let x = min(max(bounds.minX, round(anchor - width / 2)), bounds.maxX - width)
        let y = position == .top ? bounds.maxY - height : bounds.minY
        return CGRect(x: x, y: y, width: width, height: height)
    }

    var body: some View {
        let height = rowHeight
        Group {
            if items.isEmpty {
                Text(L10n.tr("no.hidden.icons"))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .frame(maxWidth: .infinity)
            } else {
                let labels = MenuBarItemLabel.labels(for: inventory ?? items)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: spacing) {
                        ForEach(items) { item in
                            let label = labels[item.id] ?? item.displayLabel
                            Button { activate(item) } label: {
                                icon(for: item)
                                    .frame(width: buttonWidth(item), height: height)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(label.text)
                            .help(label.text)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            }
        }
        .padding(.horizontal, inset)
        .frame(height: height)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func icon(for item: ManagedMenuBarItem) -> some View {
        if let image = images[item.id] {
            Image(nsImage: image).resizable().frame(width: image.size.width, height: image.size.height)
        } else if let icon = fallbackIcon(item) {
            Image(nsImage: icon).resizable().scaledToFit().frame(width: 22, height: 22)
        } else {
            Image(systemName: "menubar.rectangle").foregroundStyle(.secondary)
        }
    }
}
