// Requires the running TAIO app and com.darkside.TAIO.ITabFixture.
// Sends real keys, switches fixture windows and terminates only the fixture.
import AppKit
import ApplicationServices
import Darwin
func v(_ e:AXUIElement,_ k:String)->CFTypeRef?{var r:CFTypeRef?;AXUIElementCopyAttributeValue(e,k as CFString,&r);return r}
func nodes(_ e:AXUIElement,_ d:Int=0)->[AXUIElement]{d>14 ? []:[e]+((v(e,kAXChildrenAttribute) as? [AXUIElement]) ?? []).flatMap{nodes($0,d+1)}}
func key(_ code:CGKeyCode,_ down:Bool,_ flags:CGEventFlags){let e=CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:down)!;e.flags=flags;e.post(tap:.cghidEventTap)}
func option(_ on:Bool){let e=CGEvent(keyboardEventSource:nil,virtualKey:58,keyDown:on)!;e.type = .flagsChanged;e.flags=on ? .maskAlternate:[];e.post(tap:.cghidEventTap)}
typealias F = @convention(c)(AXUIElement,UnsafeMutablePointer<CGWindowID>)->AXError
let f=unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern:-2),"_AXUIElementGetWindow")!,to:F.self)
func number(_ e:AXUIElement)->CGWindowID{var id:CGWindowID=0;_=f(e,&id);return id}
Thread.sleep(forTimeInterval:4)
let taio=NSRunningApplication.runningApplications(withBundleIdentifier:"com.darkside.TAIO").first!
let fixture=NSRunningApplication.runningApplications(withBundleIdentifier:"com.darkside.TAIO.ITabFixture").first!
let root=AXUIElementCreateApplication(taio.processIdentifier)
let fixtureRoot=AXUIElementCreateApplication(fixture.processIdentifier)
var successes=0
for title in ["iTab fixture one","iTab fixture two","iTab fixture one"] {
 option(true);key(48,true,.maskAlternate);key(48,false,.maskAlternate);Thread.sleep(forTimeInterval:0.4)
 guard let button=nodes(root).first(where:{(v($0,kAXIdentifierAttribute) as? String)?.hasPrefix("iTab.candidate.") == true && nodes($0).contains{((v($0,kAXValueAttribute) as? String)==title || (v($0,kAXTitleAttribute) as? String)==title || (v($0,kAXDescriptionAttribute) as? String)?.contains(title)==true)}}) else {option(false);print("missing fixture candidate");break}
 let result=AXUIElementPerformAction(button,kAXPressAction as CFString)
 option(false);Thread.sleep(forTimeInterval:0.8)
 let expected=(v(fixtureRoot,kAXWindowsAttribute) as? [AXUIElement] ?? []).first{v($0,kAXTitleAttribute) as? String==title}.map(number)
 let focused=v(fixtureRoot,kAXFocusedWindowAttribute).map{number(unsafeBitCast($0,to:AXUIElement.self))}
 let windows=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
 let top=(windows.first{($0[kCGWindowLayer as String] as? Int)==0}?[kCGWindowNumber as String] as? NSNumber)?.uint32Value
 let passed=result == .success && expected != nil && expected == focused && expected == top
 print(title,"focused AND frontmost",passed)
 if passed {successes += 1}
}
fixture.terminate()
print("passed",successes,"/ 3")
exit(successes==3 ? 0:1)
