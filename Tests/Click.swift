import SwiftUI
actor SimulatedWindow: WindowDriver {
    var applied = 0
    var changed = false
    var frozen = false
    func mutate() { changed = true }
    func freeze() { frozen = true }
    func observe(_ target: Target, run: UUID) -> SceneState {
        SceneState(app: target.name, window: "Sample", controls: [
            Control(id: 2, role: "AXButton", label: changed ? "Other" : "Increment",
                    value: frozen ? "0" : String(applied), press: true, replace: false)
        ], truncated: false)
    }
    func apply(_ proposal: Proposal, target: Target, run: UUID, expected: SceneState) throws {
        guard observe(target, run: run) == expected else { throw Problem("Window changed") }
        applied += 1
    }
    func forget(_ run: UUID) {}
}

actor ModelStub {
    var inputs: [PlannerAPI.Input] = []
    var late = false
    var forever = false
    func setLate() { late = true }
    func repeatActions() { forever = true }
    func next(_ input: PlannerAPI.Input, _: Provider) async throws -> Proposal {
        inputs.append(input)
        if late {
            await withCheckedContinuation { continuation in
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { continuation.resume() }
            }
        }
        if !forever && !input.history.isEmpty { return Proposal(operation: .done, summary: "Complete") }
        return Proposal(operation: .press, target: 2, summary: "Press increment")
    }
}



@main
enum Preview {
    @MainActor
    static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let driver = SimulatedWindow()
        let model = ModelStub()
        let session = Session(desktop: driver, plan: model.next)
        session.live = true
        session.target = Target(id: 123, name: "DemoTarget", launched: nil)
        session.draft = "Describe the window"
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
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/check/\(name).png"))
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        try save("welcome")
        // Deliver events only to this test window. No global event posting or Accessibility access.
        func click(_ x: CGFloat, _ y: CGFloat, _ count: Int) {
            for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: size.height - y), modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                               context: nil, eventNumber: 1, clickCount: count, pressure: 1)!
                window.sendEvent(event)
            }
        }


        let x: CGFloat = 878
        let y: CGFloat = 611
        if CommandLine.arguments.contains("share") {
            session.start()
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        let sharing = session.phase == .sharing
        if sharing { try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval + 0.2)) }
        let start = ProcessInfo.processInfo.systemUptime
        let before = session.phase
        click(sharing ? 530 : x,y,1)
        try await Task.sleep(nanoseconds: 160_000_000)
        let first = session.phase
        let ms = Int((ProcessInfo.processInfo.systemUptime - start)*1000)
        click(sharing ? 530 : x,y,2)
        try await Task.sleep(nanoseconds: 150_000_000)
        print("start",before,"click1",first,"second click at",ms,"ms",session.phase,"model calls",await model.inputs.count,"actions",await driver.applied)
        precondition(first == (sharing ? .reviewing : .sharing) && session.phase == first)
        let actions = await driver.applied
        let count = await model.inputs.count
        precondition(actions == 0 && count == (sharing ? 1 : 0))
        print("PASS independent consent after double click")
        session.stop()
    }
}
