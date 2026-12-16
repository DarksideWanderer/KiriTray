import AppKit
import ScreenCaptureKit

@main @MainActor enum HoverCheck {
    struct Failure: Error { let message: String; init(_ why: String) {message=why} }
    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task {
            do {try await run();exit(0)}
            catch {print("FAIL",error);exit(1)}
        }
        NSApp.run()
    }
    static func delay(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }
    // Traverse only the temporary browser's native toolbar. Never inspect
    // page accessibility children, even in the isolated test profile.
    static func newTabButton(pid: pid_t, frame: CGRect) -> CGPoint? {
        func value(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(node, key as CFString, &value)
            return value
        }
        func find(_ node: AXUIElement, _ depth: Int) -> CGPoint? {
            let role = value(node, kAXRoleAttribute) as? String
            guard depth < 12, role != "AXWebArea" else { return nil }
            if role == "AXButton" {
                let labels = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute]
                    .compactMap { value(node, $0) as? String }
                if labels.contains(where: { s in ["new tab", "新建标签页", "新标签页", "打开新的标签页"].contains(where: s.lowercased().contains) }),
                   let p = value(node, kAXPositionAttribute), let s = value(node, kAXSizeAttribute),
                   CFGetTypeID(p)==AXValueGetTypeID(), CFGetTypeID(s)==AXValueGetTypeID() {
                    var origin=CGPoint.zero, size=CGSize.zero
                    AXValueGetValue(unsafeBitCast(p,to:AXValue.self),.cgPoint,&origin)
                    AXValueGetValue(unsafeBitCast(s,to:AXValue.self),.cgSize,&size)
                    let rect = CGRect(origin: origin, size: size)
                    if frame.contains(rect), rect.midY < frame.minY+62, (12...55).contains(rect.width) {
                        return CGPoint(x: rect.midX.rounded(), y: rect.midY.rounded())
                    }
                }
            }
            for child in value(node,kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                if let found = find(child,depth+1) {return found}
            }
            return nil
        }
        let root=AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root,0.15)
        guard let window=(value(root,kAXWindowsAttribute) as? [AXUIElement])?.first else {return nil}
        return find(window,0)
    }

    static func buttonPixels(window: SCWindow, at point: CGPoint) async throws -> [UInt8] {
        let filter=SCContentFilter(desktopIndependentWindow:window)
        let config=SCStreamConfiguration()
        config.sourceRect=CGRect(x:point.x-window.frame.minX-12, y:point.y-window.frame.minY-12,width:24,height:24)
        config.width=24; config.height=24; config.showsCursor=false; config.ignoreShadowsSingleWindow=true
        let image=try await SCScreenshotManager.captureImage(contentFilter:filter, configuration:config)
        guard let ctx=CGContext(data:nil,width:24,height:24,bitsPerComponent:8,bytesPerRow:24,
                                space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0) else {throw Failure("No button pixels")}
        ctx.draw(image,in:CGRect(x:0,y:0,width:24,height:24))
        return Array(UnsafeBufferPointer(start:ctx.data!.assumingMemoryBound(to:UInt8.self),count:576))
    }

    static func run() async throws {
        let compareActivation = CommandLine.arguments.contains("--reactivate")
        let tabs = compareActivation || CommandLine.arguments.contains("--tabs")
        let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let screen = CGDisplayBounds(CGMainDisplayID())
        let y = max(60, Int(screen.maxY) - 830)
        let profile = base.appending(path: ".build/interaction/video-\(UUID())")
        let page = base.appending(path: "Scripts/UITests/VideoHover.html")
        let instances = NSRunningApplication.runningApplications(withBundleIdentifier:"com.darkside.TAIO")
        let active = CommandLine.arguments.contains("--preview")
        guard CGPreflightPostEventAccess(), CGPreflightScreenCaptureAccess(),
              (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool != true,
              instances.count == (active ? 1 : 0), instances.allSatisfy({ $0.bundleURL?.path.hasSuffix("/.build/preview/KiriTray.app") == true }),
              ["cn.better365.iDock","cn.better365.iDockTool","cn.better365.iShotPro","cn.better365.iShotProHelper","com.better365.iBarPro"].allSatisfy({
                  NSRunningApplication.runningApplications(withBundleIdentifier:$0).isEmpty
              }) else {throw Failure("Check isolation and permissions")}
        guard !tabs || AXIsProcessTrusted() else { throw Failure("Missing existing AX permission") }
        try FileManager.default.createDirectory(at: profile.deletingLastPathComponent(), withIntermediateDirectories: true)
        print("preview",active,"test native tab button",tabs)
        let child=Process()
        child.executableURL = URL(fileURLWithPath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
        child.arguments = ["--user-data-dir=\(profile.path)", "--no-first-run", "--disable-background-networking",
                           "--disable-extensions", "--disable-sync", "--no-default-browser-check", "--disable-default-apps",
                           "--window-size=980,700", "--window-position=70,\(y)"] + (tabs ? ["--new-window", page.absoluteString] : ["--app=\(page.absoluteString)"])
        child.standardOutput=FileHandle.nullDevice;child.standardError=FileHandle.nullDevice
        try child.run()
        defer { if child.isRunning {child.terminate()} }
        func fixture() async throws -> SCWindow? {
            let content=try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
            return content.windows.first { $0.owningApplication?.processID == child.processIdentifier && $0.title?.hasPrefix("TAIO-VIDEO_1_") == true }
        }
        for _ in 0..<36 {
            try await delay(250)
            if try await fixture() != nil {break}
        }
        guard let w=try await fixture(), let before=CGEvent(source:nil)?.location else {throw Failure("No local video")}
        let button = tabs ? newTabButton(pid:child.processIdentifier,frame:w.frame) : nil
        guard !tabs || button != nil else { throw Failure("No isolated new tab button") }
        var last=before
        let typed = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
        func safe() -> Bool {
            guard CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown) == typed,
                  NSEvent.pressedMouseButtons==0, NSEvent.modifierFlags.intersection([.control,.shift,.command,.option]).isEmpty,
                  let mouse=CGEvent(source:nil)?.location else {return false}
            return hypot(last.x-mouse.x,last.y-mouse.y)<4
        }
        guard let source=CGEventSource(stateID:.privateState) else { throw Failure("No private event source") }
        source.localEventsSuppressionInterval=0
        func move(_ point: CGPoint) {
            guard let event=CGEvent(mouseEventSource:source,mouseType:.mouseMoved,mouseCursorPosition:point,mouseButton:.left) else {return}
            event.setIntegerValueField(.mouseEventDeltaX,value:Int64(point.x-last.x))
            event.setIntegerValueField(.mouseEventDeltaY,value:Int64(point.y-last.y))
            event.post(tap:.cghidEventTap)
            last=point
        }
        defer { if safe(), last != before { move(before) } }
        func checkedMove(_ point: CGPoint) async throws {
            guard safe() else { throw Failure("Physical input detected") }
            guard child.isRunning, NSWorkspace.shared.frontmostApplication?.processIdentifier==child.processIdentifier,
                  let hit=LongCaptureSource.at(point), hit.windowID==w.windowID, hit.pid==child.processIdentifier else {
                throw Failure("Test window lost focus or obstructed")
            }
            move(point)
            try await delay(38)
        }
        // Local fixture only. Alternate returning via activation and by a
        // single click on the inert strip of our own test document. Validate
        // the child PID, window, geometry and front app before each action.
        func returnToFixture(click: Bool) async throws {
            guard safe(), let current = try await fixture(), current.windowID == w.windowID,
                  current.frame == w.frame, let browser = NSRunningApplication(processIdentifier: child.processIdentifier),
                  browser.isActive else { throw Failure("Not the active fixture") }
            let other = NSWindow(contentRect: CGRect(x:w.frame.midX-120, y:screen.maxY-w.frame.midY-55,
                                                      width:260, height:110),
                                 styleMask:[.titled], backing:.buffered, defer:false)
            other.title = "KiriTray · 悬停对照"
            other.isReleasedWhenClosed = false
            defer { other.orderOut(nil); other.close() }
            NSApp.activate(ignoringOtherApps:true)
            other.makeKeyAndOrderFront(nil)
            try await delay(480)
            guard safe(), NSApp.isActive, other.isKeyWindow else {throw Failure("No focus change")}
            if click {
                let margin = CGPoint(x:w.frame.minX+15,y:w.frame.midY)
                func verifiedMargin() -> Bool {
                    guard safe(), NSApp.isActive, other.isKeyWindow, child.isRunning,
                          let hit=LongCaptureSource.at(margin) else {return false}
                    return hit.pid==child.processIdentifier && hit.windowID==w.windowID
                }
                guard verifiedMargin() else { throw Failure("Test margin unavailable") }
                move(margin)
                try await delay(160)
                guard let same = try await fixture(), same.windowID==w.windowID, same.frame==w.frame,
                      verifiedMargin(),
                      let down=CGEvent(mouseEventSource:source,mouseType:.leftMouseDown,mouseCursorPosition:margin,mouseButton:.left),
                      let up=CGEvent(mouseEventSource:source,mouseType:.leftMouseUp,mouseCursorPosition:margin,mouseButton:.left)
                else { throw Failure("Test margin changed") }
                down.flags=[]; up.flags=[]
                down.setIntegerValueField(.mouseEventClickState,value:1)
                up.setIntegerValueField(.mouseEventClickState,value:1)
                down.post(tap:.cghidEventTap)
                // Pair the click even if this task is cancelled.
                try? await delay(50)
                up.post(tap:.cghidEventTap)
            } else {
                guard browser.activate(options:[]) else { throw Failure("Could not reactivate test browser") }
            }
            try await delay(500)
            guard safe(), browser.isActive else { throw Failure("No return to fixture") }
            print("return via", click ? "page margin" : "application activation")
        }

        var failures=0
        for round in 0..<4 {
            if compareActivation { try await returnToFixture(click: !round.isMultiple(of:2)) }
            if let button {
                try await checkedMove(CGPoint(x:w.frame.midX,y:w.frame.midY))
                try await delay(260)
                let off=try await buttonPixels(window:w,at:button)
                try await checkedMove(CGPoint(x:button.x-5,y:button.y))
                try await checkedMove(button)
                try await delay(260)
                let on=try await buttonPixels(window:w,at:button)
                let changed=zip(off,on).filter { abs(Int($0)-Int($1)) > 4 }.count
                print("new tab highlight changed pixels", changed)
                if changed < 60 { failures+=1 }
            }
            try await delay(920)
            guard let baseline=try await fixture()?.title else { throw Failure("Lost video") }
            let row=round.isMultiple(of:2) ? w.frame.midY : w.frame.maxY-78
            let x=w.frame.minX+(round>=2 ? 50:300)
            let points=(0..<12).map {CGPoint(x:x+CGFloat($0*7),y:row)}
            for point in points { try await checkedMove(point) }
            try await delay(120)
            guard let title=try await fixture()?.title else {throw Failure("No event report")}
            let a=baseline.split(separator:"_").dropFirst().compactMap{Int($0)}
            let b=title.split(separator:"_").dropFirst().compactMap{Int($0)}
            print(round,baseline,title)
            guard a.count==8, b.count==8 else {throw Failure("Bad video counters")}
            if b[1] != 1 || a[7] != 0 || b[2]<=a[2] || b[3]<=a[3] || b[4]>a[4] || b[5]<=a[5] || b[6]<=a[6] || b[7] != 1 {failures+=1}
        }
        if failures>0 {throw Failure("Hover failed \(failures) times")}
        print("PASS control bar reappeared in all four regions")
    }
}
