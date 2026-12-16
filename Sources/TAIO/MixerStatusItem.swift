import SwiftUI
import AppKit
import CoreAudio
import Combine

enum OutputIndicator: Equatable {
    case normal, minimum, muted

    init(_ level: SoundLevel) {
        if level.mute == true { self = .muted }
        else if level.volume == 0 { self = .minimum }
        else { self = .normal }
    }

    var symbol: String { self == .normal ? "speaker.wave.2" : "speaker.slash" }

    var title: String {
        let name = L10n.tr("taio.app.mixer")
        switch self {
        case .normal: return name
        case .minimum: return name + " · " + L10n.tr("output") + " " + TAIOFormat.percent(0)
        case .muted: return name + " · " + L10n.tr("muted")
        }
    }

    @MainActor func apply(to button: NSButton) {
        let label = title
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.toolTip = label
        button.setAccessibilityLabel(label)
    }
}

/// Keep the status item independent from the SwiftUI application scene graph.
/// The view and signal indicators are released when the popover closes.
@MainActor
final class MixerStatusItem: NSObject, NSPopoverDelegate, ObservableObject {
    static let shared = MixerStatusItem()
    static let preferenceKey = "TAIO.sound.showMenuBar"
    private var item: NSStatusItem?
    private var popover: NSPopover?
    @Published private(set) var indicator = OutputIndicator.normal
    private var dashboardVisible = false
    private var wakeObserver: AnyCancellable?
    private var routeListener: SoundListener?
    private var levelListeners: [SoundListener] = []

    func setDashboardVisible(_ visible: Bool) {
        dashboardVisible = visible
        updateObservation()
    }

    // Reading two output properties needs no process discovery, audio tap
    // or open mixer panel. Both menu bar entry points share these listeners.
    private func updateObservation() {
        guard item != nil || dashboardVisible else {
            routeListener = nil
            levelListeners.removeAll()
            wakeObserver = nil
            return
        }
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.bindOutput() }
        }
        if routeListener == nil {
            routeListener = SoundListener(SoundHardware.system, SoundRole.output.selector, SoundHardware.global) { [weak self] in
                self?.bindOutput()
            }
            bindOutput()
        } else {
            refreshIndicator()
        }
    }

    private func bindOutput() {
        guard item != nil || dashboardVisible else { return }
        levelListeners.removeAll()
        if let device = SoundHardware.number(SoundHardware.system, SoundRole.output.selector), device != 0 {
            levelListeners = [SoundHardware.volume, kAudioDevicePropertyVolumeScalar, SoundHardware.mute].compactMap {
                SoundListener(device, $0, SoundRole.output.scope) { [weak self] in self?.refreshIndicator() }
            }
        }
        refreshIndicator()
    }

    private func refreshIndicator() {
        guard item != nil || dashboardVisible else { return }
        let next = OutputIndicator(SoundHardware.outputIndicatorLevel())
        guard next != indicator else { return }
        indicator = next
        if let button = item?.button { next.apply(to: button) }
    }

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
            // Reserve the original speaker's content width. AppKit adds the
            // menu bar margins separately, even for a fixed-length item.
            let buttonItem = NSStatusBar.system.statusItem(withLength: 19)
            buttonItem.autosaveName = "TAIO.sound.mixer"
            if let button = buttonItem.button {
                indicator.apply(to: button)
                button.setAccessibilityIdentifier("taio.mixer.status")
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
        updateObservation()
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
