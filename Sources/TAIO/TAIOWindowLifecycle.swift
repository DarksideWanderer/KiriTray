import AppKit
import SwiftUI

@MainActor
final class TAIOWindowLifecycle {
    static let shared = TAIOWindowLifecycle()
    static let finderLaunchArgument = "--finder-action"
    private var windows = NSHashTable<NSWindow>.weakObjects()
    private var presenter: (() -> Void)?
    private var pendingPresentation = false
    private var pendingSection: AppSection?
    private var observers: [NSObjectProtocol] = []

    private init() {
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self, let window = notification.object as? NSWindow,
                      ["main", "settings"].contains(window.identifier?.rawValue ?? "") else { return }
                self.register(window, isMain: window.identifier?.rawValue == "main")
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self, let window = notification.object as? NSWindow,
                      self.windows.contains(window) else { return }
                self.windows.remove(window)
                // AppKit finishes closing before changing the app's Dock policy.
                DispatchQueue.main.async { self.updateActivationPolicy() }
            }
        })
    }

    func installPresenter(_ action: @escaping () -> Void) {
        presenter = action
        if pendingPresentation { showMainWindow() }
    }

    func register(_ window: NSWindow, isMain: Bool) {
        windows.add(window)
        window.identifier = NSUserInterfaceItemIdentifier(isMain ? "main" : "settings")
        window.isRestorable = false
        updateActivationPolicy()
        if isMain { deliverNavigation() }
    }

    func showMainWindow(section: AppSection? = nil) {
        if let section { pendingSection = section }
        guard let presenter else { pendingPresentation = true; return }
        pendingPresentation = false
        NSApp.setActivationPolicy(.regular)
        presenter()
        NSApp.activate(ignoringOtherApps: true)
        deliverNavigation()
    }

    private func deliverNavigation() {
        guard windows.allObjects.contains(where: { $0.identifier?.rawValue == "main" && $0.isVisible }),
              let section = pendingSection else { return }
        pendingSection = nil
        DispatchQueue.main.async { NotificationCenter.default.post(name: .taioNavigate, object: section) }
    }

    private func updateActivationPolicy() {
        // Minimized windows are still open; popovers and capture panels are not
        // registered here and do not keep the Dock icon alive.
        let policy: NSApplication.ActivationPolicy = windows.allObjects.isEmpty ? .accessory : .regular
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }
}

struct TAIOWindowRegistration: NSViewRepresentable {
    @Environment(\.openWindow) private var openWindow
    var isMain = true
    func makeNSView(context: Context) -> RegistrationView {
        TAIOWindowLifecycle.shared.installPresenter { openWindow(id: "main") }
        let view = RegistrationView()
        view.isMain = isMain
        return view
    }
    func updateNSView(_ view: RegistrationView, context: Context) {}

    final class RegistrationView: NSView {
        var isMain = true
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { TAIOWindowLifecycle.shared.register(window, isMain: isMain) }
        }
    }
}

/// The status label exists even when no main window has ever been created.
struct TAIOWindowPresenter: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    func body(content: Content) -> some View {
        content.onAppear {
            TAIOWindowLifecycle.shared.installPresenter { openWindow(id: "main") }
        }
    }
}
