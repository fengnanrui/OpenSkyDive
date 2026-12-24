import SwiftUI

@main
struct OpenSkyDive: App {
    @NSApplicationDelegateAdaptor(LauncherController.self) private var controller

    var body: some Scene {
        MenuBarExtra("OpenSkyDive",systemImage:"paperplane.fill") {
            Tray(controller:controller,session:controller.session)
        }.commands {
            CommandGroup(replacing:.newItem) {
                Button("Control computer") { controller.show() }.keyboardShortcut("n")
                Button("Open workspace") { controller.workspace() }.keyboardShortcut("o",modifiers:[.command,.shift])
            }
            CommandGroup(replacing:.appSettings) {
                Button("Settings…") { controller.settings() }.keyboardShortcut(",")
            }
        }
    }
}

private struct Tray: View {
    let controller: LauncherController
    @ObservedObject var session: Session

    var body: some View {
        Button("Control computer") { controller.show() }
        Button("Read documents…") { controller.reader.show() }.disabled(session.phase.active)
        Button("Draw on screen") {
            controller.show()
            _ = ScreenInk.shared.begin()
        }.disabled(session.phase.active)
        Button("Clear annotations") {
            _ = Highlight.shared.present(.clear,frame:nil,target:nil)
        }
        if session.phase.active {
            Button(session.phase == .paused ? "Resume" : "Pause") {
                if session.phase == .paused { session.resume() } else { session.pause() }
            }
            Button("Stop",role:.destructive) { Companion.shared.invoke(2) }
        }
        Divider()
        Button("Settings…") { controller.settings() }.disabled(session.phase.active)
        Button("Open workspace") { controller.workspace() }.disabled(session.phase.active)
        Button("Try demo") { controller.workspace(demo:true) }.disabled(session.phase.active)
        Divider()
        Text(session.hotKeysReady ? "⌃⌥⌘Space to show · ⌃⌥⌘. to stop" : "Global shortcuts unavailable")
        Button("Quit OpenSkyDive") { NSApp.terminate(nil) }
    }
}
