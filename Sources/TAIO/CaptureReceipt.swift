import AppKit
import SwiftUI

/// A short-lived, click-through receipt. Never takes key status from the
/// app the user is capturing, even when TAIO has no open windows.
@MainActor
final class CaptureReceipt {
    private var panel: NSPanel?
    private var dismissal: Task<Void, Never>?

    func dismiss() {
        dismissal?.cancel()
        dismissal = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    func show(saved url: URL? = nil, error: String? = nil) {
        dismiss()
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let label = error ?? (url == nil ? L10n.tr("copied.to.clipboard") : L10n.tr("screenshot.saved"))
        let image = error != nil ? "exclamationmark.triangle.fill" : (url == nil ? "doc.on.doc.fill" : "checkmark.circle.fill")
        let content = HStack(spacing: 10) {
            Image(systemName: image).foregroundStyle(error == nil ? Color.accentColor : Color.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                if let url {
                    Text((url.path as NSString).abbreviatingWithTildeInPath)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .frame(maxWidth: min(530, screen.visibleFrame.width - 36))
        .fixedSize(horizontal: true, vertical: true)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        let view = NSHostingView(rootView: content)
        let size = view.fittingSize
        let rect = NSRect(x: screen.visibleFrame.midX - size.width/2, y: screen.visibleFrame.minY + 64,
                          width: size.width, height: size.height).integral
        let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = view
        self.panel = panel
        panel.orderFrontRegardless()
        dismissal = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(url == nil && error == nil ? 1400 : 3100)) } catch { return }
            self?.dismiss()
        }
    }
}
