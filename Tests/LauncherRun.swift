import AppKit

/// Native windows in this process only. No keystrokes to other apps or microphone.
@main enum LauncherRun {
    @MainActor static func main() async {
        NSApplication.shared.setActivationPolicy(.accessory)
        let launcher = LauncherController()
        let session = launcher.session
        let notification = Notification(name:NSApplication.didFinishLaunchingNotification)
        func settle() async throws { try await Task.sleep(for:.milliseconds(450)) }
        func window(_ title:String) throws -> NSWindow {
            guard let window = NSApp.windows.first(where:{ $0.title == title && $0.isVisible }) else {
                throw Problem("Missing window " + title)
            }
            return window
        }
        func reopen() {
            _ = launcher.applicationShouldHandleReopen(NSApp,hasVisibleWindows:false)
        }
        launcher.applicationDidFinishLaunching(notification)
        do {
            try await settle()
            let bar = try window("Control computer")
            guard let area = bar.screen?.visibleFrame, area.contains(bar.frame),
                  bar.frame.size == NSSize(width:302,height:48) else { throw Problem("Unexpected initial bar") }
            session.draft = "Open https://example.org in Safari"
            bar.setFrameOrigin(NSPoint(x:area.minX + 6,y:area.minY + 7))
            let compact = bar.frame
            session.draft = "屏幕便签 复查图表"
            session.start(entry:.typed)
            try await settle()
            let note = try window("OpenSkyDive Note")
            guard note.frame.width>200, note.isMovableByWindowBackground, session.calls==0 else {throw Problem("Note failed")}
            Highlight.shared.show(CGRect(x:120,y:120,width:180,height:44),point:true)
            let pointer = try window("OpenSkyDive Highlight")
            guard pointer.ignoresMouseEvents else {throw Problem("Pointer blocks user input")}
            session.draft = "清除标注"
            session.start(entry:.typed)
            try await settle()
            guard !note.isVisible,!pointer.isVisible else {throw Problem("Leftover annotation")}
            print("PASS typed note, click-through pointer and clear")
            session.draft="打开画笔"
            session.start(entry:.typed)
            try await settle()
            let surface=try window("OpenSkyDive Drawing")
            let tools=try window("OpenSkyDive Pen")
            let ink=ScreenInk.shared
            guard let view=surface.contentView,ink.drawing,!surface.ignoresMouseEvents,
                  tools.frame.width>250,session.calls==0 else {throw Problem("Pen did not open locally")}
            func draw(_ y:CGFloat) throws {
                for (kind,x) in [(NSEvent.EventType.leftMouseDown,130),(.leftMouseDragged,180),(.leftMouseUp,180)] {
                    guard let event=NSEvent.mouseEvent(with:kind,location:NSPoint(x:CGFloat(x),y:y),
                        modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:surface.windowNumber,
                        context:nil,eventNumber:1,clickCount:1,pressure:1) else {throw Problem("No mouse event")}
                    surface.sendEvent(event)
                }
            }
            ink.width=10
            ink.color=0
            try draw(155)
            ink.color=4
            try draw(190)
            try await settle()
            let sampleArea=NSRect(x:145,y:145,width:20,height:20)
            guard ink.count==2,let bitmap=view.bitmapImageRepForCachingDisplay(in:sampleArea) else {throw Problem("Missing strokes")}
            view.cacheDisplay(in:sampleArea,to:bitmap)
            guard let pixel=bitmap.colorAt(x:bitmap.pixelsWide/2,y:bitmap.pixelsHigh/2)?.usingColorSpace(.sRGB),
                  pixel.redComponent>0.6,pixel.greenComponent<0.6,pixel.alphaComponent>0.8 else {throw Problem("Missing red pixels")}
            func penKey(_ code:UInt16,_ chars:String,_ flags:NSEvent.ModifierFlags) throws {
                guard let event=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:surface.windowNumber,context:nil,
                    characters:chars,charactersIgnoringModifiers:chars,isARepeat:false,keyCode:code) else {throw Problem("Missing key")}
                surface.sendEvent(event)
            }
            try penKey(6,"z",.command)
            try penKey(53,"\u{1b}",[])
            guard !tools.isVisible,surface.ignoresMouseEvents,ink.count==1,!ink.drawing else {throw Problem("Undo or Esc failed")}
            session.draft="清除标注"
            session.start(entry:.typed)
            try await settle()
            guard !surface.isVisible,ink.count==0 else {throw Problem("Stale drawing")}
            print("PASS real drawing panel received two strokes, rendered red pixels, undid one, Esc restored click-through and clear removed it")
            session.draft = "Open https://example.org in Safari"
            session.start()
            try await settle()
            guard session.phase == .reviewing,let escape=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:bar.windowNumber,context:nil,characters:"\u{1b}",
                    charactersIgnoringModifiers:"\u{1b}",isARepeat:false,keyCode:53) else {throw Problem("No stop target")}
            bar.sendEvent(escape)
            try await settle()
            guard session.phase == .stopped,session.steps==0 else {throw Problem("Esc failed")}
            print("PASS Esc stops a pending action in the command bar")
            session.draft = "Open https://example.org in Safari"
            session.start()
            try await settle()
            guard session.phase == .reviewing, bar.frame.width > compact.width, area.contains(bar.frame) else {
                throw Problem("Review not contained in visible frame")
            }
            NSWorkspace.shared.notificationCenter.post(name:NSWorkspace.screensDidSleepNotification,object:nil)
            guard session.phase == .paused, session.review == nil else { throw Problem("Sleep did not pause review") }
            session.stop()
            try await settle()
            guard bar.frame == compact, session.steps == 0 else { throw Problem("Bar drift or unexpected dispatch") }
            print("PASS dragged bar expands inside screen and returns to the same spot, sleep pauses pending review")
            session.draft = "Unfinished draft"
            bar.orderOut(nil)
            reopen()
            try await settle()
            guard bar.isVisible, bar.frame == compact, session.draft == "Unfinished draft" else {
                throw Problem("Reopening lost position or draft")
            }
            launcher.settings()
            try await settle()
            let settings = try window("OpenSkyDive Settings")
            reopen()
            guard settings.isVisible, !bar.isVisible else { throw Problem("Duplicate entry while editing settings") }
            settings.close()
            try await settle()
            guard bar.isVisible else { throw Problem("Settings failed to return to the bar") }
            print("PASS reopen preserves draft and reuses settings window")
            launcher.workspace()
            try await settle()
            let desktop = try window("OpenSkyDive")
            desktop.miniaturize(nil)
            try await settle()
            guard desktop.isMiniaturized else { throw Problem("Could not minimize workspace") }
            reopen()
            try await settle()
            guard !desktop.isMiniaturized, desktop.isVisible else { throw Problem("Workspace stayed minimized") }
            launcher.workspace(demo:true)
            guard !session.live, session.draft.isEmpty else { throw Problem("Demo inherited live text") }
            session.draft = "Practice only"
            desktop.close()
            try await settle()
            _ = try window("Control computer")
            guard session.live, !session.webMode, session.draft == "Unfinished draft" else {
                throw Problem("Workspace changed live draft")
            }
            print("PASS minimized workspace restored, Try demo in existing window, original live draft recovered")
        } catch {
            print("FAIL",error,session.phase)
            exit(1)
        }
    }
}
