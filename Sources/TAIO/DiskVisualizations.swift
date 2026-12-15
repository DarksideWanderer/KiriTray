import SwiftUI

private struct TreemapTile: Identifiable {
    let id: UUID
    let node: DiskNode
    let rect: CGRect
    let depth: Int
}

struct TreemapView: View {
    let root: DiskNode
    @Binding var selection: DiskNode?

    var body: some View {
        GeometryReader { proxy in
            let tiles = TreemapLayout.tiles(for: root, in: CGRect(origin: .zero, size: proxy.size), maxDepth: 3)
            Canvas { context, _ in
                for tile in tiles {
                    let inset = tile.rect.insetBy(dx: 1.5, dy: 1.5)
                    context.fill(Path(roundedRect: inset, cornerRadius: 4), with: .color(color(for: tile)))
                    if inset.width > 70, inset.height > 34 {
                        context.draw(Text(tile.node.name).font(.caption).foregroundStyle(.primary), in: inset.insetBy(dx: 6, dy: 5))
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { point in
                selection = tiles.reversed().first(where: { $0.rect.contains(point) })?.node
            }
            .onTapGesture(count: 2) { point in
                if let node = tiles.reversed().first(where: { $0.rect.contains(point) })?.node, node.isDirectory {
                    selection = node
                }
            }
        }
        .padding(10)
    }

    private func color(for tile: TreemapTile) -> Color {
        let palette: [Color] = [.blue, .green, .orange, .purple, .pink, .cyan, .yellow]
        return palette[abs(tile.node.name.hashValue) % palette.count].opacity(max(0.32, 0.82 - Double(tile.depth) * 0.13))
    }
}

private enum TreemapLayout {
    static func tiles(for root: DiskNode, in rect: CGRect, maxDepth: Int) -> [TreemapTile] {
        var result: [TreemapTile] = []
        layout(root.children.filter { $0.size > 0 }, in: rect, depth: 0, maxDepth: maxDepth, result: &result)
        return result
    }

    private static func layout(_ nodes: [DiskNode], in rect: CGRect, depth: Int, maxDepth: Int, result: inout [TreemapTile]) {
        let total = nodes.reduce(Int64(0)) { $0 + $1.size }
        guard total > 0, rect.width > 3, rect.height > 3 else { return }
        var cursor = rect.minX
        var verticalCursor = rect.minY
        let horizontal = rect.width >= rect.height
        for (index, node) in nodes.enumerated() {
            let fraction = CGFloat(node.size) / CGFloat(total)
            let nodeRect: CGRect
            if horizontal {
                let width = index == nodes.count - 1 ? rect.maxX - cursor : rect.width * fraction
                nodeRect = CGRect(x: cursor, y: rect.minY, width: width, height: rect.height)
                cursor += width
            } else {
                let height = index == nodes.count - 1 ? rect.maxY - verticalCursor : rect.height * fraction
                nodeRect = CGRect(x: rect.minX, y: verticalCursor, width: rect.width, height: height)
                verticalCursor += height
            }
            result.append(TreemapTile(id: node.id, node: node, rect: nodeRect, depth: depth))
            if depth < maxDepth, node.isDirectory {
                layout(node.children.filter { $0.size > 0 }, in: nodeRect.insetBy(dx: 3, dy: 3), depth: depth + 1, maxDepth: maxDepth, result: &result)
            }
        }
    }
}

struct SunburstView: View {
    let root: DiskNode
    @Binding var selection: DiskNode?

    var body: some View {
        GeometryReader { proxy in
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let radius = min(size.width, size.height) * 0.43
                draw(nodes: root.children, context: &context, center: center, inner: radius * 0.22, ring: radius * 0.24, start: -.pi / 2, sweep: .pi * 2, depth: 0)
                context.draw(Text(root.name).font(.headline), at: center)
                context.draw(Text(TAIOFormat.bytes.string(fromByteCount: root.size)).font(.caption).foregroundStyle(.secondary), at: CGPoint(x: center.x, y: center.y + 18))
            }
        }
        .padding(16)
    }

    private func draw(nodes: [DiskNode], context: inout GraphicsContext, center: CGPoint, inner: CGFloat, ring: CGFloat, start: Double, sweep: Double, depth: Int) {
        guard depth < 4 else { return }
        let total = nodes.reduce(Int64(0)) { $0 + $1.size }
        guard total > 0 else { return }
        var angle = start
        for node in nodes where node.size > 0 {
            let nodeSweep = sweep * Double(node.size) / Double(total)
            var path = Path()
            path.addArc(center: center, radius: inner + ring, startAngle: .radians(angle), endAngle: .radians(angle + nodeSweep), clockwise: false)
            path.addArc(center: center, radius: inner, startAngle: .radians(angle + nodeSweep), endAngle: .radians(angle), clockwise: true)
            path.closeSubpath()
            let hue = Double(abs(node.name.hashValue % 360)) / 360
            context.fill(path, with: .color(Color(hue: hue, saturation: 0.62, brightness: 0.88).opacity(0.9)))
            context.stroke(path, with: .color(Color(nsColor: .windowBackgroundColor).opacity(0.8)), lineWidth: 1)
            draw(nodes: node.children, context: &context, center: center, inner: inner + ring, ring: ring, start: angle, sweep: nodeSweep, depth: depth + 1)
            angle += nodeSweep
        }
    }
}
