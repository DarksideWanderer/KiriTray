// Read-only probe. Only counters, no coordinates, key events, document, screen or URL data.
import AppKit
import CoreGraphics

let chrome = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").map(\.processIdentifier))
guard !chrome.isEmpty, CGPreflightListenEventAccess() else {
    print("No Chrome process or no existing input monitoring access")
    exit(2)
}
final class Totals {
    var moved=0, sentToChrome=0, withDelta=0, withModifiers=0, fromTAIO=0, generatedGestures=0, chromeDrags=0, lost=0
    var sameWindow=0, missingWindow=0, otherWindow=0
    let taio = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.darkside.TAIO").map(\.processIdentifier))
}
let summary = Totals()
let mask = [CGEventType.mouseMoved,.leftMouseDown,.leftMouseDragged,.leftMouseUp,.rightMouseDragged,.otherMouseDragged]
    .reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
let callback: CGEventTapCallBack = { _, type, event, _ in
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        summary.lost+=1
        return Unmanaged.passUnretained(event)
    }
    let isChrome = chrome.contains(pid_t(truncatingIfNeeded:event.getIntegerValueField(.eventTargetUnixProcessID)))
    let fromTAIO = summary.taio.contains(pid_t(truncatingIfNeeded:event.getIntegerValueField(.eventSourceUnixProcessID)))
        || event.getIntegerValueField(.eventSourceUserData) == 0x5441494F49424152
    if type != .mouseMoved {
        if fromTAIO {summary.generatedGestures+=1}
        if isChrome && [.leftMouseDragged,.rightMouseDragged,.otherMouseDragged].contains(type) {summary.chromeDrags+=1}
        return Unmanaged.passUnretained(event)
    }
    summary.moved += 1
    if isChrome {
        summary.sentToChrome += 1
        let hit=event.getIntegerValueField(.mouseEventWindowUnderMousePointer)
        let receiver=event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent)
        if hit==0 || receiver==0 { summary.missingWindow+=1 }
        else if hit==receiver { summary.sameWindow+=1 }
        else { summary.otherWindow+=1 }
        if event.getIntegerValueField(.mouseEventDeltaX) != 0 || event.getIntegerValueField(.mouseEventDeltaY) != 0 {summary.withDelta+=1}
        if !event.flags.intersection([.maskCommand,.maskAlternate,.maskControl,.maskShift]).isEmpty {summary.withModifiers+=1}
    }
    if fromTAIO {summary.fromTAIO+=1}
    return Unmanaged.passUnretained(event)
}
guard let tap=CGEvent.tapCreate(tap:.cgAnnotatedSessionEventTap,place:.tailAppendEventTap,options:.listenOnly,
                               eventsOfInterest:mask,callback:callback,userInfo:nil),
      let source=CFMachPortCreateRunLoopSource(kCFAllocatorDefault,tap,0) else {print("No tap");exit(2)}
CFRunLoopAddSource(CFRunLoopGetCurrent(),source,.commonModes)
let physical=CGEventSource.counterForEventType(.hidSystemState,eventType:.mouseMoved)
RunLoop.current.run(until:Date().addingTimeInterval(12))
CGEvent.tapEnable(tap:tap,enable:false)
CFRunLoopRemoveSource(CFRunLoopGetCurrent(),source,.commonModes)
CFMachPortInvalidate(tap)
print("TAIO",!summary.taio.isEmpty,"HID movements",CGEventSource.counterForEventType(.hidSystemState,eventType:.mouseMoved) &- physical,
      "observed",summary.moved,"target Chrome",summary.sentToChrome,"nonzero",summary.withDelta,"modified",summary.withModifiers,
      "same window", summary.sameWindow, "unresolved", summary.missingWindow, "different window", summary.otherWindow,
      "TAIO moves",summary.fromTAIO,"TAIO gesture events",summary.generatedGestures,"Chrome drags",summary.chromeDrags,"interruptions",summary.lost)
