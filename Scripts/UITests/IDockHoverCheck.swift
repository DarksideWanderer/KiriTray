import AppKit
import ApplicationServices
func v(_ e:AXUIElement,_ k:String)->CFTypeRef?{var r:CFTypeRef?;AXUIElementCopyAttributeValue(e,k as CFString,&r);return r}
func nodes(_ e:AXUIElement,_ d:Int=0)->[AXUIElement]{d>18 ? []:[e]+((v(e,kAXChildrenAttribute) as? [AXUIElement]) ?? []).flatMap{nodes($0,d+1)}}
func text(_ e:AXUIElement)->String{(v(e,kAXTitleAttribute) as? String) ?? (v(e,kAXValueAttribute) as? String) ?? (v(e,kAXDescriptionAttribute) as? String) ?? ""}
func move(_ p:CGPoint){CGEvent(mouseEventSource:nil,mouseType:.mouseMoved,mouseCursorPosition:p,mouseButton:.left)?.post(tap:.cghidEventTap);Thread.sleep(forTimeInterval:1)}
// Allow the fixture to finish opening both windows and the Dock insertion animation.
Thread.sleep(forTimeInterval:3)
let app=NSRunningApplication.runningApplications(withBundleIdentifier:"com.darkside.TAIO").first!
let root=AXUIElementCreateApplication(app.processIdentifier)
app.activate(options:[])
Thread.sleep(forTimeInterval:1)
if let row=nodes(root).first(where:{v($0,kAXRoleAttribute) as? String=="AXRow" && nodes($0).contains{text($0)=="iDock 窗口预览"}}){AXUIElementSetAttributeValue(row,kAXSelectedAttribute as CFString,kCFBooleanTrue)}
Thread.sleep(forTimeInterval:1)
if let toggle=nodes(root).first(where:{v($0,kAXRoleAttribute) as? String=="AXCheckBox" && text($0).contains("悬停系统 Dock")}),v(toggle,kAXValueAttribute) as? Int==0 {AXUIElementPerformAction(toggle,kAXPressAction as CFString)}
let screen=CGDisplayBounds(CGMainDisplayID());move(CGPoint(x:screen.midX,y:screen.maxY-1))
let dock=NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.dock").first!
let items=nodes(AXUIElementCreateApplication(dock.processIdentifier))
guard let fixture=NSRunningApplication.runningApplications(withBundleIdentifier:"com.darkside.TAIO.ITabFixture").first,
      let fixtureURL=fixture.bundleURL?.standardizedFileURL else {exit(2)}
guard let item=items.first(where:{(v($0,kAXURLAttribute) as? URL)?.standardizedFileURL==fixtureURL}) else {exit(2)}
var p=CGPoint.zero;var s=CGSize.zero
AXValueGetValue(unsafeBitCast(v(item,kAXPositionAttribute)!,to:AXValue.self),.cgPoint,&p)
AXValueGetValue(unsafeBitCast(v(item,kAXSizeAttribute)!,to:AXValue.self),.cgSize,&s)
move(CGPoint(x:p.x+s.width/2,y:p.y+s.height/2));Thread.sleep(forTimeInterval:2)
let counts = nodes(root).filter{v($0,kAXIdentifierAttribute) as? String=="iDock.windowCount"}.compactMap{v($0,kAXValueAttribute) as? String}
print("counts", counts)
var passed = counts.contains { $0.contains("共 2 个窗口") }
if let button=nodes(root).first(where:{v($0,kAXRoleAttribute) as? String=="AXButton" && text($0)=="切换到 iTab fixture one"}) {
 print("click",AXUIElementPerformAction(button,kAXPressAction as CFString).rawValue);Thread.sleep(forTimeInterval:1)
 let focused=v(AXUIElementCreateSystemWide(),kAXFocusedApplicationAttribute).map{unsafeBitCast($0,to:AXUIElement.self)}
 let win=focused.flatMap{v($0,kAXFocusedWindowAttribute)}.map{unsafeBitCast($0,to:AXUIElement.self)}
 print("focused",win.map{text($0)} ?? "none")
 passed = passed && win.map{text($0)} == "iTab fixture one"
}else{print("FAIL no preview button"); passed = false}
NSRunningApplication.runningApplications(withBundleIdentifier:"com.darkside.TAIO.ITabFixture").first?.terminate()

exit(passed ? 0 : 1)
