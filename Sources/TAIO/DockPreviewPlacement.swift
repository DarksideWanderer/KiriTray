import Foundation

/// AppKit coordinates: bottom-left origin, including secondary displays.
enum DockPreviewPlacement {
    enum Edge: String { case bottom, left, right }
    static func frame(size: CGSize, icon: CGRect?, screen: CGRect, visible: CGRect, edge: Edge = .bottom) -> CGRect {
        let bounds = visible.intersection(screen).insetBy(dx: 8, dy: 8)
        let size = CGSize(width: min(size.width, bounds.width), height: min(size.height, bounds.height))
        var origin = CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2)
        if let icon {
            switch edge {
            case .bottom:
                origin = CGPoint(x: icon.midX - size.width / 2, y: icon.maxY + 8)
            case .left:
                origin = CGPoint(x: icon.maxX + 8, y: icon.midY - size.height / 2)
            case .right:
                origin = CGPoint(x: icon.minX - size.width - 8, y: icon.midY - size.height / 2)
            }
        }
        origin.x = min(max(origin.x, bounds.minX), bounds.maxX - size.width)
        origin.y = min(max(origin.y, bounds.minY), bounds.maxY - size.height)
        return CGRect(origin: origin, size: size)
    }
}

struct DockPreviewLayout {
    let thumbnail: CGSize
    let panel: CGSize
    let showTitles: Bool

    init(frames: [CGRect], availableWidth: CGFloat) {
        let single = frames.count == 1
        showTitles = frames.count > 1
        let maximum = max(1, availableWidth - 24)
        let width = min(single ? 206 : 178, max(1, maximum - 16))
        let aspect = single ? frames[0].height / max(frames[0].width, 1) : 0.59
        let height = frames.isEmpty ? 46 : min(134, max(90, (width * aspect).rounded()))
        thumbnail = CGSize(width: width, height: height)
        let columns = CGFloat(min(max(1, frames.count), 4))
        // The title belongs to the panel. Individual titles disambiguate siblings.
        panel = CGSize(width: min(maximum, (width + 8) * columns + (columns - 1) * 4 + 8),
                       height: height + 40 + (showTitles ? 22 : 0))
    }
}
