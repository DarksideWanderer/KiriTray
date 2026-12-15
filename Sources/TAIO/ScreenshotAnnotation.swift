import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

enum ScreenshotAnnotationTool: String, CaseIterable, Identifiable {
    case rectangle
    case ellipse
    case line
    case arrow
    case pen
    case highlighter
    case mosaic
    case text
    case number

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rectangle: L10n.tr("rectangle")
        case .ellipse: L10n.tr("ellipse")
        case .line: L10n.tr("line")
        case .arrow: L10n.tr("arrow")
        case .pen: L10n.tr("brush")
        case .highlighter: L10n.tr("highlight")
        case .mosaic: L10n.tr("pixelate")
        case .text: L10n.tr("text.screenshotannotation")
        case .number: L10n.tr("number")
        }
    }

    var symbol: String {
        switch self {
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .line: "line.diagonal"
        case .arrow: "arrow.up.right"
        case .pen: "pencil"
        case .highlighter: "highlighter"
        case .mosaic: "checkerboard.rectangle"
        case .text: "textformat"
        case .number: "1.circle"
        }
    }
}

struct ScreenshotAnnotation: Identifiable {
    let id: UUID
    let tool: ScreenshotAnnotationTool
    var start: CGPoint
    var end: CGPoint
    var points: [CGPoint]
    var text: String
    var color: NSColor
    var lineWidth: CGFloat
}

@MainActor
final class ScreenshotAnnotationModel: ObservableObject {
    @Published var tool: ScreenshotAnnotationTool = .rectangle
    @Published var color: Color = .red
    @Published var lineWidth: CGFloat = 4
    @Published private(set) var annotations: [ScreenshotAnnotation] = []
    @Published private(set) var draft: ScreenshotAnnotation?
    @Published var canUndo = false
    @Published var canRedo = false

    private var undoStack: [[ScreenshotAnnotation]] = []
    private var redoStack: [[ScreenshotAnnotation]] = []

    var resolvedColor: NSColor {
        NSColor(color).usingColorSpace(.deviceRGB) ?? .systemRed
    }

    func begin(at point: CGPoint) {
        guard tool != .text && tool != .number else { return }
        draft = ScreenshotAnnotation(
            id: UUID(),
            tool: tool,
            start: point,
            end: point,
            points: [point],
            text: "",
            color: tool == .highlighter ? resolvedColor.withAlphaComponent(0.38) : resolvedColor,
            lineWidth: lineWidth
        )
    }

    func update(to point: CGPoint) {
        guard var draft else { return }
        draft.end = point
        if draft.tool == .pen {
            if let last = draft.points.last, hypot(point.x - last.x, point.y - last.y) < 0.002 { return }
            draft.points.append(point)
        }
        self.draft = draft
    }

    func finish(at point: CGPoint) {
        guard var draft else { return }
        draft.end = point
        self.draft = nil
        let distance = hypot(point.x - draft.start.x, point.y - draft.start.y)
        if draft.tool == .pen {
            guard draft.points.count > 2 else { return }
        } else if draft.tool != .highlighter {
            guard distance > 0.005 else { return }
        }
        commit(draft)
    }

    func addText(_ text: String, at point: CGPoint) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        commit(ScreenshotAnnotation(id: UUID(), tool: .text, start: point, end: point, points: [], text: value, color: resolvedColor, lineWidth: lineWidth))
    }

    func addNumber(at point: CGPoint) {
        let number = annotations.filter { $0.tool == .number }.count + 1
        commit(ScreenshotAnnotation(id: UUID(), tool: .number, start: point, end: point, points: [], text: "\(number)", color: resolvedColor, lineWidth: lineWidth))
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(annotations)
        annotations = previous
        updateAvailability()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(annotations)
        annotations = next
        updateAvailability()
    }

    func clear() {
        guard !annotations.isEmpty else { return }
        undoStack.append(annotations)
        annotations = []
        redoStack.removeAll()
        updateAvailability()
    }

    private func commit(_ annotation: ScreenshotAnnotation) {
        undoStack.append(annotations)
        annotations.append(annotation)
        redoStack.removeAll()
        updateAvailability()
    }

    private func updateAvailability() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }
}

struct ScreenshotAnnotationCanvas: NSViewRepresentable {
    let image: NSImage
    @ObservedObject var model: ScreenshotAnnotationModel
    let onTextRequest: (CGPoint) -> Void

    func makeNSView(context: Context) -> ScreenshotAnnotationCanvasView {
        let view = ScreenshotAnnotationCanvasView()
        view.image = image
        view.model = model
        view.onTextRequest = onTextRequest
        return view
    }

    func updateNSView(_ nsView: ScreenshotAnnotationCanvasView, context: Context) {
        nsView.image = image
        nsView.model = model
        nsView.onTextRequest = onTextRequest
        nsView.needsDisplay = true
    }
}

final class ScreenshotAnnotationCanvasView: NSView {
    var image: NSImage?
    weak var model: ScreenshotAnnotationModel?
    var onTextRequest: ((CGPoint) -> Void)?

    private var startPoint: CGPoint?

    override var acceptsFirstResponder: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        drawComposition(in: imageRect, context: context, includeDraft: true)
    }

    override func mouseDown(with event: NSEvent) {
        guard let point = normalizedPoint(from: convert(event.locationInWindow, from: nil)) else { return }
        startPoint = point
        model?.begin(at: point)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let point = normalizedPoint(from: convert(event.locationInWindow, from: nil)) else { return }
        model?.update(to: point)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let point = normalizedPoint(from: convert(event.locationInWindow, from: nil)), let model else {
            startPoint = nil
            return
        }
        switch model.tool {
        case .text:
            onTextRequest?(point)
        case .number:
            model.addNumber(at: point)
        default:
            model.finish(at: point)
        }
        startPoint = nil
        needsDisplay = true
    }

    func renderedImage() -> NSImage? {
        guard let image else { return nil }
        let size = image.size
        guard size.width > 0, size.height > 0,
              let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(size.width.rounded()),
                pixelsHigh: Int(size.height.rounded()),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
              ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        drawComposition(in: NSRect(origin: .zero, size: size), context: context.cgContext, includeDraft: false)
        NSGraphicsContext.restoreGraphicsState()
        return NSImage(size: size, flipped: false) { _ in
            bitmap.draw(in: NSRect(origin: .zero, size: size))
            return true
        }
    }

    private var imageRect: CGRect {
        guard let image, image.size.width > 0, image.size.height > 0 else { return bounds }
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        return CGRect(
            x: bounds.midX - size.width / 2,
            y: bounds.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    private func normalizedPoint(from point: CGPoint) -> CGPoint? {
        let rect = imageRect
        guard rect.contains(point), rect.width > 0, rect.height > 0 else { return nil }
        return CGPoint(x: (point.x - rect.minX) / rect.width, y: 1 - (point.y - rect.minY) / rect.height)
    }

    private func viewPoint(_ point: CGPoint, in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + point.x * rect.width, y: rect.minY + (1 - point.y) * rect.height)
    }

    private func drawComposition(in rect: CGRect, context: CGContext, includeDraft: Bool) {
        guard let image else { return }
        context.saveGState()
        context.setFillColor(NSColor.clear.cgColor)
        context.clear(rect)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: [.interpolation: NSImageInterpolation.high])
        var all = model?.annotations ?? []
        if includeDraft, let draft = model?.draft { all.append(draft) }
        for annotation in all { draw(annotation, image: image, rect: rect, context: context) }
        context.restoreGState()
    }

    private func draw(_ annotation: ScreenshotAnnotation, image: NSImage, rect: CGRect, context: CGContext) {
        let start = viewPoint(annotation.start, in: rect)
        let end = viewPoint(annotation.end, in: rect)
        let lineWidth = max(1, annotation.lineWidth)
        context.saveGState()
        annotation.color.setStroke()
        annotation.color.setFill()
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        switch annotation.tool {
        case .rectangle:
            context.stroke(CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y)))

        case .ellipse:
            context.strokeEllipse(in: CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y)))

        case .line:
            context.move(to: start); context.addLine(to: end); context.strokePath()

        case .arrow:
            context.move(to: start); context.addLine(to: end); context.strokePath()
            drawArrowHead(from: start, to: end, in: context, lineWidth: lineWidth)

        case .pen:
            guard let first = annotation.points.first else { break }
            context.move(to: viewPoint(first, in: rect))
            for point in annotation.points.dropFirst() { context.addLine(to: viewPoint(point, in: rect)) }
            context.strokePath()

        case .highlighter:
            context.setLineWidth(max(8, lineWidth * 4))
            context.setLineCap(.round)
            context.move(to: start); context.addLine(to: end); context.strokePath()

        case .mosaic:
            drawMosaic(annotation: annotation, image: image, rect: rect, context: context)

        case .text:
            drawText(annotation.text, at: start, lineWidth: lineWidth, color: annotation.color)

        case .number:
            let radius = max(11, lineWidth * 3)
            let circle = CGRect(x: start.x - radius, y: start.y - radius, width: radius * 2, height: radius * 2)
            annotation.color.setFill()
            context.fillEllipse(in: circle)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: radius * 1.25, weight: .bold),
                .foregroundColor: NSColor.white
            ]
            let string = NSAttributedString(string: annotation.text, attributes: attributes)
            let size = string.size()
            string.draw(at: CGPoint(x: start.x - size.width / 2, y: start.y - size.height / 2))
        }
        context.restoreGState()
    }

    private func drawArrowHead(from start: CGPoint, to end: CGPoint, in context: CGContext, lineWidth: CGFloat) {
        let angle = atan2(end.y - start.y, end.x - start.x)
        let length = max(10, lineWidth * 4)
        let left = CGPoint(x: end.x - length * cos(angle - .pi / 6), y: end.y - length * sin(angle - .pi / 6))
        let right = CGPoint(x: end.x - length * cos(angle + .pi / 6), y: end.y - length * sin(angle + .pi / 6))
        context.move(to: end); context.addLine(to: left)
        context.move(to: end); context.addLine(to: right)
        context.strokePath()
    }

    private func drawMosaic(annotation: ScreenshotAnnotation, image: NSImage, rect: CGRect, context: CGContext) {
        let start = viewPoint(annotation.start, in: rect)
        let end = viewPoint(annotation.end, in: rect)
        let target = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
        guard target.width > 2, target.height > 2,
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let imageBounds = CGRect(origin: .zero, size: rect.size)
        let normalized = CGRect(
            x: (target.minX - rect.minX) / rect.width,
            y: (target.minY - rect.minY) / rect.height,
            width: target.width / rect.width,
            height: target.height / rect.height
        )
        let pixelRect = CGRect(
            x: normalized.minX * CGFloat(cgImage.width),
            y: (1 - normalized.maxY) * CGFloat(cgImage.height),
            width: normalized.width * CGFloat(cgImage.width),
            height: normalized.height * CGFloat(cgImage.height)
        ).integral.intersection(CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
        guard !pixelRect.isEmpty, let cropped = cgImage.cropping(to: pixelRect) else { return }
        let filter = CIFilter.pixellate()
        filter.inputImage = CIImage(cgImage: cropped)
        filter.scale = Float(max(8, annotation.lineWidth * 4))
        guard let output = filter.outputImage,
              let pixellated = CIContext(options: nil).createCGImage(output, from: output.extent) else { return }
        context.saveGState()
        context.interpolationQuality = .none
        context.draw(pixellated, in: target.intersection(imageBounds))
        context.restoreGState()
    }

    private func drawText(_ text: String, at point: CGPoint, lineWidth: CGFloat, color: NSColor) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: max(14, lineWidth * 5), weight: .semibold),
            .foregroundColor: color,
            .backgroundColor: NSColor.black.withAlphaComponent(0.15)
        ]
        NSAttributedString(string: text, attributes: attributes).draw(at: point)
    }
}

struct ScreenshotAnnotationEditor: View {
    let image: NSImage
    let onSave: (NSImage) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = ScreenshotAnnotationModel()
    @State private var textPoint: CGPoint?
    @State private var textValue = ""

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            ScreenshotAnnotationCanvas(
                image: image,
                model: model,
                onTextRequest: { point in
                    textPoint = point
                    textValue = ""
                }
            )
            .background(.black.opacity(0.06))
            Divider()
            footer
        }
        .frame(minWidth: 920, minHeight: 640)
        .sheet(isPresented: Binding(get: { textPoint != nil }, set: { if !$0 { textPoint = nil } })) {
            VStack(alignment: .leading, spacing: 16) {
                Text(L10n.tr("add.text")).font(.headline)
                TextField(L10n.tr("enter.text"), text: $textValue)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addText)
                HStack {
                    Spacer()
                    Button(L10n.tr("cancel")) { textPoint = nil }
                    Button(L10n.tr("add"), action: addText)
                        .buttonStyle(.borderedProminent)
                        .disabled(textValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(20)
            .frame(width: 360)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            ForEach(ScreenshotAnnotationTool.allCases) { tool in
                Button {
                    model.tool = tool
                } label: {
                    Label(tool.title, systemImage: tool.symbol)
                        .labelStyle(.iconOnly)
                        .frame(width: 30, height: 28)
                }
                .buttonStyle(.bordered)
                .tint(model.tool == tool ? .accentColor : nil)
                .help(tool.title)
            }
            Divider().frame(height: 22)
            ColorPicker(L10n.tr("color"), selection: $model.color, supportsOpacity: false)
                .labelsHidden()
            Slider(value: $model.lineWidth, in: 1...18) { Text(L10n.tr("line.width")) }
                .frame(width: 120)
            Text("\(Int(model.lineWidth)) pt")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Divider().frame(height: 22)
            Button { model.undo() } label: { Label(L10n.tr("undo"), systemImage: "arrow.uturn.backward") }
                .disabled(!model.canUndo)
                .keyboardShortcut("z", modifiers: .command)
            Button { model.redo() } label: { Label(L10n.tr("redo"), systemImage: "arrow.uturn.forward") }
                .disabled(!model.canRedo)
                .keyboardShortcut("z", modifiers: [.command, .shift])
            Button { model.clear() } label: { Label(L10n.tr("clear"), systemImage: "trash") }
                .disabled(model.annotations.isEmpty)
            Spacer()
            Button(L10n.tr("cancel")) { dismiss() }
            Button(L10n.tr("save")) { save() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
        .padding(12)
    }

    private var footer: some View {
        HStack {
            Text(L10n.tr("drag.to.annotate.click.for.text.or.numbers"))
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(L10n.tr("annotations", "\(model.annotations.count)"))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.bar)
    }

    private func addText() {
        guard let textPoint else { return }
        model.addText(textValue, at: textPoint)
        self.textPoint = nil
        textValue = ""
    }

    private func save() {
        guard let rendered = renderedImage() else { return }
        onSave(rendered)
        dismiss()
    }

    private func renderedImage() -> NSImage? {
        // Recreate the canvas once at image resolution so export does not depend on window size.
        let view = ScreenshotAnnotationCanvasView(frame: NSRect(origin: .zero, size: image.size))
        view.image = image
        view.model = model
        return view.renderedImage()
    }
}
