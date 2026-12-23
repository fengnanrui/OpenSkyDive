import AppKit

@main enum Pilot {
    // Do not start a new live test gesture while someone is moving the mouse.
    static func waitForIdlePointer() async throws {
        for _ in 0..<200 {
            if CGEventSource.secondsSinceLastEventType(.hidSystemState,eventType:.mouseMoved) > 1.5,
               CGEventSource.secondsSinceLastEventType(.hidSystemState,eventType:.scrollWheel) > 1.5,
               ![CGMouseButton.left,.right,.center].contains(where:{
                   CGEventSource.buttonState(.combinedSessionState,button:$0)
               }) { return }
            try await Task.sleep(for:.milliseconds(150))
        }
        throw Problem("Mouse busy. Run the live checks while the pointer is idle.")
    }

    @MainActor static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let url = URL(fileURLWithPath:CommandLine.arguments[1])
        guard let choice = AppChoice(url), choice.running.isEmpty else { print("Trial app unavailable or running"); exit(1) }
        var failure = false
        do {
            if CommandLine.arguments.contains("model") {
                try await model(choice)
            } else {
                let target = try await choice.open()
                try await Task.sleep(for:.seconds(1))
                let desktop = Desktop(), run = UUID()
                await desktop.allowWindows(run)
                var view = try await desktop.observe(target,run:run)
                print("Launch",target.id,view.window,view.controls.map(\.label))
                func pointer(_ op:Operation,_ points:[Int]) async throws {
                    try await waitForIdlePointer()
                    print("Capturing",view.window)
                    let frame = try await WindowVision.capture(target:target,scene:view,scope:.window)
                    print("Bounds",frame.bounds,points)
                    let change = Proposal(operation:op,summary:"Trial",points:points)
                    let item = try change.validate(in:view,image:frame)!
                    let review = try Runtime().review(change,item:item,scene:view,live:true)
                    try await desktop.gesture(review,frame:frame,target:target,run:run)
                    try await Task.sleep(for:.milliseconds(480))
                    view = try await desktop.observe(target,run:run)
                    print("After",op,view.window,view.controls.map { $0.label + " " + $0.value })
                }
                try await pointer(.click,[250,540])
                guard view.controls.contains(where:{ $0.value == "Red selected" }) else { throw Problem("Click missed") }
                let prior = try await WindowVision.capture(target:target,scene:view,scope:.window)
                try await pointer(.drag,[250,540,750,540])
                guard view.controls.contains(where:{ $0.value == "Dropped on blue" }) else { throw Problem("Drag missed") }
                let after = try await WindowVision.capture(target:target,scene:view,scope:.window)
                let change = Proposal(operation:.drag,summary:"Test release",points:[250,540,750,540])
                let path = try PointerPath(change,frame:prior)
                // The previous drag left the cursor at the far end, not at the start.
                do {
                    try path.requirePosition()
                    throw Problem("Accepted a displaced pointer")
                } catch let problem as Problem where problem.message.contains("Mouse moved") {
                    print("PASS displaced pointer rejected before mouse down")
                }
                do {
                    try path.recheck(prior,after)
                    throw Problem("Failed to detect a changed drop zone")
                } catch let problem as Problem where problem.message.contains("target changed") {
                    print("PASS pixel drift at drop target rejected")
                }
                let review = try Runtime().review(change,item:path.control,scene:view,live:true)
                try await waitForIdlePointer()
                let interruption = Task { try await desktop.gesture(review,frame:after,target:target,run:run) }
                let observer = Desktop()
                for _ in 0..<90 {
                    try await Task.sleep(for:.milliseconds(15))
                    let interim = try await observer.observe(target,run:run)
                    if interim.controls.contains(where:{ $0.value == "Moving" }) {
                        interruption.cancel()
                        break
                    }
                }
                do {
                    try await interruption.value
                    throw Problem("Did not stop drag")
                } catch let problem as Problem where problem.message.contains("Drag interrupted") {}
                try await Task.sleep(for:.milliseconds(300))
                view = try await desktop.observe(target,run:run)
                guard view.controls.contains(where:{ $0.value == "Released early" }),
                      !CGEventSource.buttonState(.combinedSessionState,button:.left) else { throw Problem("Mouse not released") }
                print("PASS interrupted live drag releases mouse early")
                guard let other = view.controls.first(where:{ $0.switchWindow == true && $0.label == "Workshop" }) else { throw Problem("No web window") }
                try await desktop.apply(Proposal(operation:.switchWindow,target:other.id,summary:"Show page"),target:target,run:run,expected:view)
                try await Task.sleep(for:.milliseconds(500))
                view = try await desktop.observe(target,run:run)
                print("Switched",view.window,view.controls.map(\.label))
                guard view.window == "Workshop" else { throw Problem("Wrong window") }
                try await pointer(.click,[500,540])
                guard view.window == "Stock shown" else { throw Problem("Web click missed") }
                try await pointer(.wheelDown,[500,600])
                guard view.window == "Chart visible" else { throw Problem("Web wheel failed") }
                try await pointer(.click,[500,730])
                guard view.window == "Canvas selected" else { throw Problem("Canvas click failed") }
                print("PASS native mouse, drag, window switch, WebKit dynamic DOM, scroll and canvas")
            }
        } catch { print("FAIL",error); failure = true }
        for app in choice.running where app.bundleURL?.standardizedFileURL == url.standardizedFileURL { _ = app.terminate() }
        if failure { exit(1) }
    }
}

extension Pilot {
    @MainActor static func model(_ choice:AppChoice) async throws {
        let session = Session()
        session.live = true
        session.provider.local = true
        session.navigate = true
        session.appChoices = [choice]
        session.draft = "Open CanvasTrial. In Color Board drag the red circle onto the blue square. Then switch to the Workshop window and click Show stock."
        session.start()
        defer { session.stop() }
        let deadline = Date().addingTimeInterval(180)
        let steps: [Operation] = [.openApp,.drag,.switchWindow,.click]
        while session.phase.active && Date() < deadline {
            let i = session.steps
            if session.phase == .sharing, let view = session.scene {
                print("Stage",i,view.window,session.events.last?.title ?? "")
                if i == steps.count {
                    guard let target = session.activeTarget, target.id == choice.running.first?.processIdentifier,
                          try await Desktop().observe(target,run:UUID()).window == "Stock shown" else { throw Problem("Missing independent web result") }
                    print("PASS Apple model → launch → native drag → window switch → web click, independent DOM result")
                    return
                }
                if i > 0 {
                    guard session.activeTarget?.id == choice.running.first?.processIdentifier,
                          view.window == (i == 3 ? "Workshop" : "Color Board") else { throw Problem("Wrong window") }
                }
                if i == 2 && !view.controls.contains(where:{ $0.value == "Dropped on blue" }) { throw Problem("Model drag did not land") }
                if steps[i].pointer {
                    if let error = session.visionError { throw Problem(error) }
                    if session.pixels != nil { session.share(session.shareID,includePixels:true,pointer:true) }
                    else if !session.readingImage { session.readWindow(session.shareID,scope:.window) }
                } else { session.share(session.shareID) }
            } else if session.phase == .reviewing, let r = session.review {
                print("Model",r.proposal)
                guard i < steps.count, r.proposal.operation == steps[i], r.risk == .consequential else { throw Problem("Unexpected action") }
                if i == 0 && session.launchPath != choice.url.path { throw Problem("Wrong path") }
                if i == 2 && r.item.label != "Workshop" { throw Problem("Wrong window") }
                if let p = r.proposal.points {
                    let drag = i == 1 && p.count == 4 && (155...345).contains(p[0]) && (430...650).contains(p[1])
                        && (650...850).contains(p[2]) && (400...660).contains(p[3])
                    let click = i == 3 && p.count == 2 && (340...660).contains(p[0]) && (435...630).contains(p[1])
                    guard drag || click else { throw Problem("Declined model path outside expected area") }
                    try await waitForIdlePointer()
                }
                session.approve(r.id)
                guard session.phase == .reviewing else { throw Problem("Ungated action") }
                session.approve(r.id,confirmed:true)
            }
            try await Task.sleep(for:.milliseconds(130))
        }
        print(session.phase,session.events.last?.detail ?? "")
        throw Problem("Model flow incomplete")
    }
}
