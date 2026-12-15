import AppKit
import ApplicationServices
func v(_ e:AXUIElement,_ k:String)->CFTypeRef? {var r:CFTypeRef?;AXUIElementCopyAttributeValue(e,k as CFString,&r);return r}
func nodes(_ e:AXUIElement,_ depth:Int=0)->[AXUIElement] {depth>18 ? [] : [e]+((v(e,kAXChildrenAttribute) as? [AXUIElement]) ?? []).flatMap{nodes($0,depth+1)}}
func text(_ e:AXUIElement)->String{(v(e,kAXTitleAttribute) as? String) ?? (v(e,kAXValueAttribute) as? String) ?? (v(e,kAXDescriptionAttribute) as? String) ?? ""}
Thread.sleep(forTimeInterval:4)
let app=NSRunningApplication.runningApplications(withBundleIdentifier:"com.darkside.TAIO").first!
let fixture=NSRunningApplication.runningApplications(withBundleIdentifier:"com.darkside.TAIO.ScrollFixture").first!
fixture.activate(options:[]);Thread.sleep(forTimeInterval:1)
let root=AXUIElementCreateApplication(app.processIdentifier)
if let row=nodes(root).first(where:{v($0,kAXRoleAttribute) as? String == "AXRow" && nodes($0).contains{v($0,kAXIdentifierAttribute) as? String == "sidebar.screenshot"}}) { AXUIElementSetAttributeValue(row,kAXSelectedAttribute as CFString,kCFBooleanTrue) }
Thread.sleep(forTimeInterval:0.5)
if let captureButton = nodes(root).first(where: { v($0,kAXRoleAttribute) as? String == "AXButton" && v($0,kAXIdentifierAttribute) as? String == "capture.begin" }) { print("begin", AXUIElementPerformAction(captureButton,kAXPressAction as CFString).rawValue) }
Thread.sleep(forTimeInterval:1)
let overlays = (CGWindowListCopyWindowInfo(.optionOnScreenOnly,kCGNullWindowID) as? [[String:Any]] ?? []).filter { ($0[kCGWindowOwnerPID as String] as? Int32) == app.processIdentifier && ($0[kCGWindowLayer as String] as? Int ?? 0) >= Int(CGWindowLevelForKey(.screenSaverWindow)) }
guard !overlays.isEmpty else { print("FAIL no visible selection overlay; no mouse events sent"); fixture.terminate();exit(1) }
let fixtureWindow = (CGWindowListCopyWindowInfo(.optionOnScreenOnly,kCGNullWindowID) as? [[String:Any]] ?? []).first { ($0[kCGWindowOwnerPID as String] as? Int32) == fixture.processIdentifier && ($0[kCGWindowLayer as String] as? Int) == 0 }!
let rect = CGRect(dictionaryRepresentation: fixtureWindow[kCGWindowBounds as String] as! NSDictionary)!
let from = CGPoint(x:rect.minX+25,y:rect.minY+55), to = CGPoint(x:rect.maxX-25,y:rect.maxY-25)
CGWarpMouseCursorPosition(from)
CGEvent(mouseEventSource:nil,mouseType:.mouseMoved,mouseCursorPosition:from,mouseButton:.left)?.post(tap:.cghidEventTap)
Thread.sleep(forTimeInterval:0.3)
for (kind,p) in [(CGEventType.leftMouseDown,from),(.leftMouseDragged,to),(.leftMouseUp,to)] {
 CGEvent(mouseEventSource:nil,mouseType:kind,mouseCursorPosition:p,mouseButton:.left)?.post(tap:.cghidEventTap);Thread.sleep(forTimeInterval:0.2)
}
Thread.sleep(forTimeInterval:0.5)
func button(_ title:String)->AXUIElement? {nodes(root).first{v($0,kAXRoleAttribute) as? String == "AXButton" && v($0,kAXIdentifierAttribute) as? String == "capture." + title}}
let captureFolder=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("TAIO/Captures")
let before=Set((try? FileManager.default.contentsOfDirectory(atPath:captureFolder.path)) ?? [])
guard let long=button("takeLongScreenshot") else { print("FAIL long toolbar unavailable");exit(1) }
print("long chosen after region selection",AXUIElementPerformAction(long,kAXPressAction as CFString).rawValue)
Thread.sleep(forTimeInterval:0.8)
for down in [true,false] { CGEvent(keyboardEventSource:nil,virtualKey:53,keyDown:down)?.post(tap:.cghidEventTap) }
Thread.sleep(forTimeInterval:1.5)
let after=Set((try? FileManager.default.contentsOfDirectory(atPath:captureFolder.path)) ?? [])
print("cancel keeps capture library unchanged", after == before)
if let captureButton = nodes(root).first(where: { v($0,kAXRoleAttribute) as? String == "AXButton" && v($0,kAXIdentifierAttribute) as? String == "capture.begin" }) { AXUIElementPerformAction(captureButton,kAXPressAction as CFString) }
Thread.sleep(forTimeInterval:0.5)
let visible = (CGWindowListCopyWindowInfo(.optionOnScreenOnly,kCGNullWindowID) as? [[String:Any]] ?? []).contains { ($0[kCGWindowOwnerPID as String] as? Int32) == app.processIdentifier && ($0[kCGWindowLayer as String] as? Int ?? 0) >= Int(CGWindowLevelForKey(.screenSaverWindow)) }
print("new selection works after cancellation",visible)
for down in [true,false] { CGEvent(keyboardEventSource:nil,virtualKey:53,keyDown:down)?.post(tap:.cghidEventTap) }
fixture.terminate();exit(after == before && visible ? 0:1)
