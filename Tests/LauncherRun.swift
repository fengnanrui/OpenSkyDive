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
            let note = try window("Tandem Note")
            guard note.frame.width>200, note.isMovableByWindowBackground, session.calls==0 else {throw Problem("Note failed")}
            Highlight.shared.show(CGRect(x:120,y:120,width:180,height:44),point:true)
            let pointer = try window("Tandem Highlight")
            guard pointer.ignoresMouseEvents else {throw Problem("Pointer blocks user input")}
            session.draft = "清除标注"
            session.start(entry:.typed)
            try await settle()
            guard !note.isVisible,!pointer.isVisible else {throw Problem("Leftover annotation")}
            print("PASS typed note, click-through pointer and clear")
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
            let settings = try window("Tandem Settings")
            reopen()
            guard settings.isVisible, !bar.isVisible else { throw Problem("Duplicate entry while editing settings") }
            settings.close()
            try await settle()
            guard bar.isVisible else { throw Problem("Settings failed to return to the bar") }
            print("PASS reopen preserves draft and reuses settings window")
            launcher.workspace()
            try await settle()
            let desktop = try window("Tandem")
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
