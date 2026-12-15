import AppKit
import SwiftUI
import CoreGraphics

enum ScreenshotKeyAction: Equatable {
    case copy, save, cancel
    static func action(keyCode: UInt16, repeating: Bool, modifiers: NSEvent.ModifierFlags) -> Self? {
        guard !repeating, modifiers.intersection([.command, .control, .option, .shift]).isEmpty else { return nil }
        switch keyCode { case 36, 76: return .copy; case 49: return .save; case 53: return .cancel; default: return nil }
    }
}

enum CaptureAction: Equatable, Sendable { case copy, save, longScreenshot, recording }

enum CaptureSelectionPolicy {
    static func actions(for action: CaptureAction) -> [CaptureAction] {
        action == .recording ? [.recording] : [.copy, .save, .longScreenshot]
    }
}

struct CaptureTarget {
    var action: CaptureAction = .copy
    let rect: CGRect
    let windowID: CGWindowID?
    let windowIDs: Set<CGWindowID>

    init(rect: CGRect, windowID: CGWindowID?, windowIDs: Set<CGWindowID> = []) {
        self.rect = rect
        self.windowID = windowID
        self.windowIDs = windowIDs
    }
}

enum CaptureGeometry {
    static func quartzRect(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }
    static func dragRect(from start: CGPoint, to end: CGPoint) -> CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x-start.x), height: abs(end.y-start.y))
    }
}

@MainActor
final class CaptureSelection {
    private var panels: [NSPanel] = []
    private var completion: ((CaptureTarget?, [CGRect]) -> Void)?
    private var targets: [CaptureTarget] = []

    func cancel() { finish(nil) }

    func begin(frozen: FrozenCapture?, options: CaptureCoordinator? = nil, crosshair: Bool = true, hints: Bool = true, completion: @escaping (CaptureTarget?, [CGRect]) -> Void) {
        guard panels.isEmpty else { return }
        self.completion = completion
        let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []).compactMap { entry -> CaptureTarget? in
            guard (entry[kCGWindowLayer as String] as? Int) == 0,
                  (entry[kCGWindowOwnerPID as String] as? Int32) != ProcessInfo.processInfo.processIdentifier,
                  let raw = entry[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: raw), rect.width > 30, rect.height > 30,
                  let id = entry[kCGWindowNumber as String] as? UInt32 else { return nil }
            return CaptureTarget(rect: rect, windowID: id)
        }
        targets = windows
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        for screen in NSScreen.screens {
            let panel = SelectionPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .screenSaver
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.acceptsMouseMovedEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let view = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.screenFrame = screen.frame
            view.primaryHeight = primaryHeight
            view.targets = windows
            view.options = options
            view.defaultAction = frozen == nil ? .recording : .copy
            if let frozen {
                let bounds = CaptureGeometry.quartzRect(screen.frame, primaryHeight: primaryHeight)
                guard let frame = frozen.frames.first(where: { $0.bounds == bounds }) else {
                    finish(nil)
                    return
                }
                view.frozen = frame
            }
            view.crosshair = crosshair; view.hints = hints
            view.finish = { [weak self] target in self?.finish(target) }
            panel.contentView = view
            panels.append(panel)
            panel.orderFrontRegardless()
            if screen.frame.contains(NSEvent.mouseLocation) { panel.makeKey(); panel.makeFirstResponder(view) }
            view.updateSelection()
        }
    }

    private func finish(_ target: CaptureTarget?) {
        for panel in panels { panel.orderOut(nil); panel.contentView = nil; panel.close() }
        panels.removeAll()
        let callback = completion
        completion = nil
        let rects = targets.filter { target?.windowIDs.contains($0.windowID ?? 0) == true }.map(\.rect)
        targets.removeAll()
        callback?(target, rects)
    }
}

private final class SelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class SelectionView: NSView {
    var targets: [CaptureTarget] = []
    var frozen: FrozenCapture.Frame?
    var screenFrame = CGRect.zero
    var primaryHeight: CGFloat = 0
    var finish: ((CaptureTarget?) -> Void)?
    private var selected: CaptureTarget?
    private var selectedWindowIDs: Set<CGWindowID> = []
    private var start: CGPoint?
    private var dragged = false
    weak var options: CaptureCoordinator?
    var defaultAction: CaptureAction = .copy
    var crosshair = true
    var hints = true
    private var confirmed = false
    private var toolbar: NSView?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { window?.makeKey(); window?.makeFirstResponder(self); updateSelection() }
    override func mouseMoved(with event: NSEvent) { updateSelection() }
    func updateSelection() {
        guard !confirmed else { return }
        let point = NSEvent.mouseLocation
        let quartz = CGPoint(x: point.x, y: primaryHeight - point.y)
        selected = targets.first { $0.rect.contains(quartz) }
            ?? CaptureTarget(rect: CaptureGeometry.quartzRect(screenFrame, primaryHeight: primaryHeight), windowID: nil)
        needsDisplay = true
    }
    override func mouseDown(with event: NSEvent) {
        guard !confirmed else { return }
        let point = screenPoint(event)
        if defaultAction != .recording, event.modifierFlags.contains(.shift), let hovered = hoveredWindow(at: point), let id = hovered.windowID {
            if selectedWindowIDs.contains(id) { selectedWindowIDs.remove(id) } else { selectedWindowIDs.insert(id) }
            start = nil
            dragged = false
            selected = hovered
            needsDisplay = true
            return
        }
        start = point
        dragged = false
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        updateDrag(from: start, to: screenPoint(event))
    }
    private func screenPoint(_ event: NSEvent) -> CGPoint {
        window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
    }
    private func updateDrag(from start: CGPoint, to end: CGPoint) {
        let rect = CaptureGeometry.dragRect(from: start, to: end).intersection(screenFrame)
        guard rect.width > 4, rect.height > 4 else { return }
        dragged = true
        selected = CaptureTarget(rect: CaptureGeometry.quartzRect(rect, primaryHeight: primaryHeight), windowID: nil)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        guard !confirmed else { return }
        if let start {
            // Fast/coalesced drags can omit the final mouseDragged callback.
            updateDrag(from: start, to: screenPoint(event))
            confirmSelection()
        }
        start = nil
    }
    private func confirmSelection() {
        if !selectedWindowIDs.isEmpty {
            let rects = targets.filter { selectedWindowIDs.contains($0.windowID ?? 0) }.map(\.rect)
            if let first = rects.first {
                selected = CaptureTarget(rect: rects.dropFirst().reduce(first) { $0.union($1) }, windowID: nil, windowIDs: selectedWindowIDs)
            }
        }
        guard selected != nil else { return }
        confirmed = true
        if defaultAction == .recording, let options, let selected {
            let local = CaptureGeometry.quartzRect(selected.rect, primaryHeight: primaryHeight)
                .offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY).intersection(bounds)
            let host = NSHostingView(rootView: RecordingSelectionBar(capture: options,
                pixels: CGSize(width: selected.rect.width * (window?.backingScaleFactor ?? 1),
                               height: selected.rect.height * (window?.backingScaleFactor ?? 1)),
                start: { [weak self] in self?.complete(.recording) },
                reselect: { [weak self] in self?.reselect() },
                cancel: { [weak self] in self?.finish?(nil) }))
            host.frame = RecordingSelectionBar.placement(size: host.fittingSize, in: bounds, target: local)
            addSubview(host)
            toolbar = host
            needsDisplay = true
            return
        }
        let bar = NSVisualEffectView()
        bar.blendingMode = .withinWindow
        bar.material = .popover
        bar.state = .active
        bar.wantsLayer = true
        bar.layer?.cornerRadius = ToolStyle.radius
        bar.layer?.masksToBounds = true
        bar.layer?.borderWidth = 0.7
        bar.layer?.borderColor = NSColor.separatorColor.cgColor
        let stack = NSStackView(); stack.orientation = .horizontal; stack.spacing = 8
        var actions: [(String, Selector)] = CaptureSelectionPolicy.actions(for: defaultAction).map {
            switch $0 {
            case .copy: (L10n.tr("copy"), #selector(takeScreenshot))
            case .save: (L10n.tr("save"), #selector(saveScreenshot))
            case .longScreenshot: (L10n.tr("scroll"), #selector(takeLongScreenshot))
            case .recording: (L10n.tr("start.recording"), #selector(takeRecording))
            }
        }
        actions += [(L10n.tr("reselect"), #selector(reselect)), (L10n.tr("cancel"), #selector(cancel))]
        for (title, action) in actions {
            let button = NSButton(title: title, target: self, action: action)
            button.bezelStyle = .rounded
            let symbol: String
            switch action {
            case #selector(takeScreenshot): symbol = "doc.on.doc"
            case #selector(saveScreenshot): symbol = "square.and.arrow.down"
            case #selector(takeLongScreenshot): symbol = "arrow.up.and.down.square"
            case #selector(takeRecording): symbol = "record.circle"
            case #selector(reselect): symbol = "arrow.counterclockwise"
            default: symbol = "xmark"
            }
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.imagePosition = .imageLeading
            button.imageHugsTitle = true
            button.controlSize = .regular
            button.refusesFirstResponder = true
            if action == #selector(takeScreenshot) { button.toolTip = L10n.tr("copy.to.clipboard.enter") }
            if action == #selector(saveScreenshot) { button.toolTip = L10n.tr("save.to.screenshot.folder.space") }
            if action == actions.first?.1 {
                button.bezelColor = .controlAccentColor
                if defaultAction == .recording { button.keyEquivalent = "\r" }
            }
            button.setAccessibilityIdentifier("capture." + NSStringFromSelector(action))
            if action == #selector(takeLongScreenshot) { button.isEnabled = (selected?.windowIDs.count ?? 0) < 2 }
            stack.addArrangedSubview(button)
        }
        bar.addSubview(stack); addSubview(bar)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 10), stack.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -10), stack.centerYAnchor.constraint(equalTo: bar.centerYAnchor)])
        let local = CaptureGeometry.quartzRect(selected!.rect, primaryHeight: primaryHeight).offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY).intersection(bounds)
        let width = min(bounds.width - 16, stack.fittingSize.width + 20)
        let y = local.minY >= 62 ? local.minY - 56 : min(bounds.maxY - 56, local.maxY + 8)
        bar.frame = CGRect(x: min(max(8, local.maxX - width), bounds.maxX - width - 8), y: max(8, y), width: width, height: 48)
        toolbar = bar
        needsDisplay = true
    }
    @objc private func takeScreenshot() { complete(.copy) }
    @objc private func saveScreenshot() { complete(.save) }
    @objc private func takeLongScreenshot() { complete(.longScreenshot) }
    @objc private func takeRecording() { complete(.recording) }
    @objc private func cancel() { finish?(nil) }
    @objc private func reselect() {
        toolbar?.removeFromSuperview(); toolbar = nil; confirmed = false
        selectedWindowIDs.removeAll(); updateSelection()
    }
    private func complete(_ action: CaptureAction) {
        guard var target = selected else { return }
        target.action = action
        finish?(target)
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { finish?(nil); return }
        if let key = ScreenshotKeyAction.action(keyCode: event.keyCode, repeating: event.isARepeat, modifiers: event.modifierFlags) {
            if defaultAction != .recording {
                if !confirmed { confirmSelection() }
                complete(key == .save ? .save : .copy)
                return
            }
            if key == .copy {
                if !confirmed { confirmSelection(); return }
                complete(.recording)
                return
            }
        }
        if !confirmed, !event.isARepeat,
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
           (defaultAction == .recording ? event.keyCode == 49 : event.keyCode == 3) {
            selectedWindowIDs.removeAll()
            selected = CaptureTarget(rect: CaptureGeometry.quartzRect(screenFrame, primaryHeight: primaryHeight), windowID: nil)
            confirmSelection()
            return
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "r":
            copyColor(format: .rgb)
        case "h":
            copyColor(format: .hex)
        case "z":
            copyColor(format: .css)
        default:
            break
        }
    }
    // The overlay owns pointer gestures until the user explicitly unfreezes.
    override func scrollWheel(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) { finish?(nil) }
    override func draw(_ dirtyRect: NSRect) {
        if let frozen { NSGraphicsContext.current?.cgContext.draw(frozen.image, in: bounds) }
        let shade = NSBezierPath(rect: bounds)
        shade.windingRule = .evenOdd
        if let selected {
            let rect = CaptureGeometry.quartzRect(selected.rect, primaryHeight: primaryHeight)
            let local = rect.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY).intersection(bounds)
            if !local.isEmpty { shade.append(NSBezierPath(rect: local)) }
        }
        NSColor.black.withAlphaComponent(0.28).setFill()
        shade.fill()
        for window in targets where selectedWindowIDs.contains(window.windowID ?? 0) {
            drawWindowOutline(window.rect, color: .controlAccentColor, lineWidth: 3)
        }
        if let selected {
            let global = CaptureGeometry.quartzRect(selected.rect, primaryHeight: primaryHeight)
            let local = global.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY).intersection(bounds)
            NSColor.controlAccentColor.setStroke()
            let path = NSBezierPath(rect: local.insetBy(dx: 1, dy: 1)); path.lineWidth = 2; path.stroke()
        }
        if crosshair, !confirmed {
            let point = convert(window?.convertPoint(fromScreen: NSEvent.mouseLocation) ?? .zero, from: nil)
            NSColor.white.withAlphaComponent(0.5).setStroke()
            let path = NSBezierPath(); path.move(to: CGPoint(x: point.x, y: 0)); path.line(to: CGPoint(x: point.x, y: bounds.height))
            path.move(to: CGPoint(x: 0, y: point.y)); path.line(to: CGPoint(x: bounds.width, y: point.y)); path.stroke()
        }
        guard hints else { return }
        let hint: String
        if defaultAction == .recording {
            if confirmed, options != nil { return }
            hint = confirmed ? L10n.tr("enter.to.record.shortcut.again.to.stop.esc") : L10n.tr("record.click.or.drag.space.full.screen.esc")
        } else {
            hint = confirmed ? L10n.tr("enter.copy.space.save.choose.scroll.to.scroll") : L10n.tr("click.or.drag.shift.multi.select.f.full")
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white
        ]
        let size = hint.size(withAttributes: attributes)
        var badge = CGRect(x: (bounds.width - size.width) / 2 - 14, y: 24,
                           width: size.width + 28, height: size.height + 16).integral
        if let toolbar, badge.intersects(toolbar.frame.insetBy(dx: -6, dy: -6)) {
            badge.origin.y = bounds.maxY - badge.height - 48
        }
        NSColor(white: 0.10, alpha: 0.94).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 9, yRadius: 9).fill()
        hint.draw(at: CGPoint(x: badge.minX + 14, y: badge.minY + 8), withAttributes: attributes)
    }

    private func hoveredWindow(at point: CGPoint) -> CaptureTarget? {
        let quartz = CGPoint(x: point.x, y: primaryHeight - point.y)
        return targets.first { $0.rect.contains(quartz) }
    }

    private func drawWindowOutline(_ rect: CGRect, color: NSColor, lineWidth: CGFloat) {
        let global = CaptureGeometry.quartzRect(rect, primaryHeight: primaryHeight)
        let local = global.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY).intersection(bounds)
        color.setStroke()
        let path = NSBezierPath(rect: local.insetBy(dx: 1, dy: 1))
        path.lineWidth = lineWidth
        path.stroke()
    }

    private enum ColorFormat { case rgb, hex, css }

    private func copyColor(format: ColorFormat) {
        let point = NSEvent.mouseLocation
        let quartz = CGPoint(x: point.x, y: primaryHeight - point.y)
        guard let color = frozen?.color(at: quartz) else { return }
        let rgb = [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
        let value: String
        switch format {
        case .rgb: value = rgb.map(String.init).joined(separator: ", ")
        case .hex: value = String(format: "#%02X%02X%02X", rgb[0], rgb[1], rgb[2])
        case .css: value = String(format: "rgb(%d, %d, %d)", rgb[0], rgb[1], rgb[2])
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
}
