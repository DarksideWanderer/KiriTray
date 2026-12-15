import AppKit
import ApplicationServices
func v(_ e:AXUIElement,_ k:String)->CFTypeRef? {var r:CFTypeRef?;AXUIElementCopyAttributeValue(e,k as CFString,&r);return r}
func nodes(_ e:AXUIElement,_ depth:Int=0)->[AXUIElement] {depth>18 ? [] : [e]+((v(e,kAXChildrenAttribute) as? [AXUIElement]) ?? []).flatMap{nodes($0,depth+1)}}
func text(_ e:AXUIElement)->String{(v(e,kAXTitleAttribute) as? String) ?? (v(e,kAXValueAttribute) as? String) ?? (v(e,kAXDescriptionAttribute) as? String) ?? ""}
Thread.sleep(forTimeInterval:4)
let app=NSRunningApplication.runningApplications(withBundleIdentifier:"com.darkside.TAIO").first!
let fixture=NSRunningApplication.runningApplications(withBundleIdentifier:"com.darkside.TAIO.ITabFixture").first!
fixture.activate(options:[]);Thread.sleep(forTimeInterval:1)
let root=AXUIElementCreateApplication(app.processIdentifier)
if let row=nodes(root).first(where:{v($0,kAXRoleAttribute) as? String == "AXRow" && nodes($0).contains{v($0,kAXIdentifierAttribute) as? String == "sidebar.screenshot"}}) { AXUIElementSetAttributeValue(row,kAXSelectedAttribute as CFString,kCFBooleanTrue) }
Thread.sleep(forTimeInterval:0.5)
if let captureButton = nodes(root).first(where: { v($0,kAXRoleAttribute) as? String == "AXButton" && v($0,kAXIdentifierAttribute) as? String == "capture.begin" }) { print("begin", AXUIElementPerformAction(captureButton,kAXPressAction as CFString).rawValue) }
Thread.sleep(forTimeInterval:1)
let overlays = (CGWindowListCopyWindowInfo(.optionOnScreenOnly,kCGNullWindowID) as? [[String:Any]] ?? []).filter { ($0[kCGWindowOwnerPID as String] as? Int32) == app.processIdentifier && ($0[kCGWindowLayer as String] as? Int ?? 0) >= Int(CGWindowLevelForKey(.screenSaverWindow)) }
guard !overlays.isEmpty else { print("FAIL no visible selection overlay; no mouse events sent"); fixture.terminate();exit(1) }
func drag(){
 CGWarpMouseCursorPosition(CGPoint(x:650,y:350))
 CGEvent(mouseEventSource:nil,mouseType:.mouseMoved,mouseCursorPosition:CGPoint(x:650,y:350),mouseButton:.left)?.post(tap:.cghidEventTap)
 Thread.sleep(forTimeInterval:0.3)
 for (kind,p) in [(CGEventType.leftMouseDown,CGPoint(x:650,y:350)),(.leftMouseDragged,CGPoint(x:1050,y:620)),(.leftMouseUp,CGPoint(x:1050,y:620))]{CGEvent(mouseEventSource:nil,mouseType:kind,mouseCursorPosition:p,mouseButton:.left)?.post(tap:.cghidEventTap);Thread.sleep(forTimeInterval:0.15)}
 Thread.sleep(forTimeInterval:0.5)
}
func button(_ title: String) -> AXUIElement? {
    nodes(root).first { v($0, kAXIdentifierAttribute) as? String == "capture." + title }
}
drag()
let captureIDs = Set(nodes(root).compactMap { v($0,kAXIdentifierAttribute) as? String }.filter { $0.hasPrefix("capture.") })
let toolbar = captureIDs.contains("capture.saveScreenshot") && captureIDs.contains("capture.takeScreenshot") && captureIDs.contains("capture.takeLongScreenshot") && !captureIDs.contains("capture.takeRecording")
print("toolbar stays after mouse up",toolbar)

print("buttons",nodes(root).filter{v($0,kAXRoleAttribute) as? String == "AXButton"}.map{text($0)})
if let reselect=button("reselect"){AXUIElementPerformAction(reselect,kAXPressAction as CFString)}
Thread.sleep(forTimeInterval:0.3);print("reselect dismisses toolbar",button("takeScreenshot")==nil)
drag()
let captureFolder=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("TAIO/Captures")
let before=Set((try? FileManager.default.contentsOfDirectory(atPath:captureFolder.path)) ?? [])
let clipboardCount = NSPasteboard.general.changeCount
if let capture=button("takeScreenshot"){print("complete",AXUIElementPerformAction(capture,kAXPressAction as CFString).rawValue)}
Thread.sleep(forTimeInterval:5)
let after=Set((try? FileManager.default.contentsOfDirectory(atPath:captureFolder.path)) ?? [])
print("unexpected legacy files",after.subtracting(before).count)
if !toolbar { for down in [true,false] { CGEvent(keyboardEventSource:nil,virtualKey:53,keyDown:down)?.post(tap:.cghidEventTap) } }
fixture.terminate()
exit(toolbar && after == before && NSPasteboard.general.changeCount != clipboardCount && NSPasteboard.general.types?.contains(.png) == true ? 0:1)
