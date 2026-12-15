import Foundation
import Testing
@testable import TAIO

struct DockPreviewPlacementTests {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let size = CGSize(width: 400, height: 190)

    @Test func compactSingleWindowOmitsDuplicateLabel() {
        let one = DockPreviewLayout(frames: [screen], availableWidth: screen.width)
        #expect(!one.showTitles && one.panel.width == one.thumbnail.width + 16)
        #expect(one.panel.width < 240 && one.panel.height < 180)
        let many = DockPreviewLayout(frames: Array(repeating: screen, count: 12), availableWidth: 540)
        #expect(many.showTitles && many.panel.width <= 516)
    }

    @Test func bottomDockRespectsMagnifiedIconAndScreenEdge() {
        let icon = CGRect(x: 1380, y: 5, width: 60, height: 90)
        let frame = DockPreviewPlacement.frame(size: size, icon: icon, screen: screen, visible: screen)
        #expect(frame.minY >= icon.maxY + 8)
        #expect(screen.contains(frame))
        #expect(!frame.intersects(icon))
    }
    @Test func sideDocksAndSecondaryScreenStaySeparateFromIcons() {
        for x: CGFloat in [0, 1380] {
            let icon = CGRect(x: x, y: 400, width: 60, height: 60)
            let frame = DockPreviewPlacement.frame(size: size, icon: icon, screen: screen, visible: screen, edge: x == 0 ? .left : .right)
            #expect(!frame.intersects(icon))
            #expect(screen.contains(frame))
        }
        let secondary = screen.offsetBy(dx: -1440, dy: -200)
        let icon = CGRect(x: -1000, y: -200, width: 60, height: 60)
        let frame = DockPreviewPlacement.frame(size: size, icon: icon, screen: secondary, visible: secondary)
        #expect(secondary.contains(frame))
        #expect(frame.minY == icon.maxY + 8)
    }
}
