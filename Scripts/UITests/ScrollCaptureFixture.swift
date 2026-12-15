import AppKit
final class FixtureDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
 func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
 func windowDidMove(_ notification: Notification) { updateTitle(notification.object as? NSWindow) }
 func updateTitle(_ window: NSWindow?) {
  guard let window, let view = window.contentView else { return }
  let rect = window.convertToScreen(view.bounds)
  let top = (NSScreen.screens.first?.frame.height ?? 0) - rect.maxY
  window.title = "TAIO 滚动测试 · 内容坐标 \(Int(rect.minX)),\(Int(top)) \(Int(rect.width))×\(Int(rect.height))"
 }
}
final class Rows: NSView {
 override var isFlipped: Bool { true }
 override func draw(_ dirty: NSRect) {
  for n in 0..<60 {
   let rect=NSRect(x:0,y:n*50,width:600,height:50)
   NSColor(calibratedHue:CGFloat(n%17)/17,saturation:0.35,brightness:0.85,alpha:1).setFill();rect.fill()
   ("TAIO 滚动测试 · 第 \(n+1) 行 · 内容 ABC \(n*19)" as NSString).draw(at:NSPoint(x:25,y:n*50+12),withAttributes:[.font:NSFont.systemFont(ofSize:22),.foregroundColor:NSColor.black])
  }
 }
}
let app=NSApplication.shared;app.setActivationPolicy(.regular)
let delegate = FixtureDelegate(); app.delegate = delegate
let menu = NSMenu(); let appItem = NSMenuItem(); let appMenu = NSMenu()
appMenu.addItem(withTitle:"退出滚动测试",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
appItem.submenu=appMenu;menu.addItem(appItem);app.mainMenu=menu
let window=NSWindow(contentRect:NSRect(x:450,y:650,width:600,height:500),styleMask:[.titled,.closable],backing:.buffered,defer:false)
window.isReleasedWhenClosed=false;window.title="TAIO 滚动截图测试";window.delegate=delegate
let fixedBars = CommandLine.arguments.contains("--fixed-bars")
let content = window.contentView!
let scroll = NSScrollView(frame: content.bounds.insetBy(dx: 0, dy: fixedBars ? 50 : 0))
scroll.hasVerticalScroller = !fixedBars
scroll.autoresizingMask = [.width, .height]
scroll.documentView = Rows(frame: NSRect(x: 0, y: 0, width: 600, height: 3000))
content.addSubview(scroll)
if fixedBars {
    for (title, y) in [("固定顶栏", 450), ("固定底栏", 0)] {
        let label = NSTextField(labelWithString: title)
        label.frame = NSRect(x: 24, y: y + 12, width: 450, height: 26)
        label.font = .systemFont(ofSize: 18, weight: .semibold)
        content.addSubview(label)
    }
}
window.makeKeyAndOrderFront(nil);delegate.updateTitle(window);app.activate(ignoringOtherApps:true);app.run()
