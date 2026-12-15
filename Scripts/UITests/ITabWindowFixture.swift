import AppKit
let app = NSApplication.shared
app.setActivationPolicy(.regular)
var windows: [NSWindow] = []
for (index,title) in ["iTab fixture one", "iTab fixture two"].enumerated() {
 let w = NSWindow(contentRect:NSRect(x:300+index*35,y:300+index*35,width:500,height:300),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
 w.title=title;w.isReleasedWhenClosed=false;let content=NSView(frame:w.contentView!.bounds)
 content.wantsLayer=true;content.layer?.backgroundColor=(index == 0 ? NSColor.systemTeal : NSColor.systemOrange).cgColor
 let label=NSTextField(labelWithString:title);label.font = .systemFont(ofSize:32,weight:.bold);label.textColor = .white;label.frame=NSRect(x:30,y:140,width:440,height:60);content.addSubview(label)
 w.contentView=content;windows.append(w);w.makeKeyAndOrderFront(nil)
}
app.activate(ignoringOtherApps:true)
app.run()
