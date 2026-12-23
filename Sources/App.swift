import SwiftUI

@main
struct Tandem: App {
    @StateObject private var session: Session = {
        let session = Session()
        session.provider.local = LocalModel.available
        return session
    }()
    var body: some Scene {
        Window("Tandem", id: "workspace") {
            MainWindow(session:session)
        }.windowStyle(.hiddenTitleBar).defaultSize(width: 1024, height: 720)
            .windowResizability(.contentMinSize)
            .commands { CommandGroup(replacing: .newItem) {} }
        MenuBarExtra("Tandem",systemImage:"paperplane.fill") {
            Tray(session:session)
        }
    }
}

private struct MainWindow: View {
    @ObservedObject var session: Session
    @Environment(\.openWindow) private var open
    var body: some View {
        Workspace(session:session)
            .onAppear {
                Companion.shared.install(for:session) {
                    NSApp.activate(ignoringOtherApps:true)
                    open(id:"workspace")
                    NSApp.windows.first(where:{ $0.title == "Tandem" })?.makeKeyAndOrderFront(nil)
                }
            }.onChange(of:session.phase) { _,_ in Companion.shared.update() }
            .onDisappear { Companion.shared.update() }
    }
}

private struct Tray: View {
    @ObservedObject var session: Session
    @Environment(\.openWindow) private var open
    var body: some View {
        Text("Tandem · " + session.phase.rawValue)
        Button("Show Tandem") {
            NSApp.activate(ignoringOtherApps:true)
            open(id:"workspace")
        }
        if session.live {
            Button("Quick reply · ⌃⌥⌘Return") { Companion.shared.invoke(3) }
        }
        if session.phase.active {
            Button(session.phase == .paused ? "Resume" : "Pause") {
                if session.phase == .paused { session.resume() } else { session.pause() }
            }
            Button("Stop",role:.destructive) { session.stop() }
        }
        Text(session.hotKeysReady ? "⌃⌥⌘Space to show · ⌃⌥⌘. to stop" : "Global shortcuts unavailable")
        Divider()
        Button("Quit Tandem") { session.stop(); NSApp.terminate(nil) }
    }
}
