import SwiftUI
import AppKit

/// Keep the status item independent from the SwiftUI application scene graph.
/// The view and signal indicators are released when the popover closes.
@MainActor
final class MixerStatusItem: NSObject, NSPopoverDelegate {
    static let shared = MixerStatusItem()
    static let preferenceKey = "TAIO.sound.showMenuBar"
    private var item: NSStatusItem?
    private var popover: NSPopover?

    func setVisible(_ visible: Bool) {
        if visible {
            guard item == nil else { return }
            // AppKit puts an unpositioned status item on the far left. When
            // iBar is collapsed that position is outside the visible screen.
            // Register a fallback next to our control, never write over a
            // position saved by the user or move another app's icon.
            let defaults = UserDefaults.standard
            let anchor = defaults.double(forKey: "NSStatusItem Preferred Position TAIO.iBar.control")
            let position = anchor > 60 ? anchor - 48 : 290
            defaults.register(defaults: ["NSStatusItem Preferred Position TAIO.sound.mixer": position])
            let buttonItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            buttonItem.autosaveName = "TAIO.sound.mixer"
            if let button = buttonItem.button {
                button.image = NSImage(systemSymbolName: "speaker.wave.2", accessibilityDescription: L10n.tr("app.mixer"))
                button.toolTip = L10n.tr("taio.app.mixer")
                button.setAccessibilityIdentifier("taio.mixer.status")
                button.setAccessibilityLabel(L10n.tr("app.mixer"))
                button.setAccessibilityIdentifier("TAIO.sound.mixer")
                button.target = self
                button.action = #selector(toggle)
            }
            item = buttonItem
        } else {
            popover?.close()
            popover = nil
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
        }
    }

    @objc private func toggle() {
        guard let button = item?.button else { return }
        if let popover, popover.isShown { popover.performClose(nil); return }
        let panel = NSPopover()
        panel.animates = false
        panel.behavior = .transient
        panel.delegate = self
        panel.contentViewController = NSHostingController(rootView: QuickSoundPanel { [weak self] in
            self?.popover?.close()
            TAIOWindowLifecycle.shared.showMainWindow(section: .sound)
        })
        popover = panel
        panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    func popoverDidClose(_ notification: Notification) {
        guard let panel = notification.object as? NSPopover, panel === popover else { return }
        panel.contentViewController = nil
        popover = nil
    }
}
