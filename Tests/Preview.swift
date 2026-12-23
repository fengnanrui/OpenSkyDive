import SwiftUI

@main
enum Preview {
    @MainActor
    static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let session = Session(delay: 2_000_000)
        let size = NSSize(width: 975, height: 680)
        let host = NSHostingView(rootView: Workspace(session: session).frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        func save(_ name: String) throws {
            window.display()
            host.layoutSubtreeIfNeeded()
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/\(name).png"))
        }
        try await Task.sleep(nanoseconds: 850_000_000)
        try save("welcome")
        // Deliver events only to this test window. No global event posting or Accessibility access.
        func click(_ x: CGFloat, _ y: CGFloat) {
            for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: size.height - y), modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                               context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                window.sendEvent(event)
            }
        }
        click(580, 335)
        try await Task.sleep(nanoseconds: 120_000_000)
        precondition(session.draft.hasPrefix("Weekend plans:"))
        click(880, 603)
        try await Task.sleep(nanoseconds: 850_000_000)
        precondition(session.phase == .reviewing && session.note == Note())
        click(820, 615)
        try await Task.sleep(nanoseconds: 850_000_000)
        precondition(session.phase == .reviewing && session.note == Note(title: "Weekend plans"))
        try save("review")
        click(795, 38)
        try await Task.sleep(nanoseconds: 850_000_000)
        precondition(session.phase == .paused)
        click(795, 38)
        try await Task.sleep(nanoseconds: 850_000_000)
        precondition(session.phase == .reviewing)
        click(820, 615)
        try await Task.sleep(nanoseconds: 850_000_000)
        precondition(session.phase == .finished && session.note.body == "Hike at sunrise, then brunch.")
        try save("finished")
        print("PASS  SwiftUI sample, Run, Approve, Pause, Resume and final approval")
    }
}
