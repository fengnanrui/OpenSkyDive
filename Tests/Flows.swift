import AppKit

@main enum Flows {
    static let jobs = [
        ("Read the bar chart. Pass the name of the region with the tallest bar to the next app, then write that name alone in the document.", "WEST"),
        ("Read the design review invitation. Pass only the room name to the next app and replace the document body with that single name.", "Maple"),
        ("Find the service marked by a red status indicator. Pass its name to the next app and write only that name in the document.", "Billing"),
        ("First read the requested color from the document. Pass only that color to Preview. In Preview find the service with the matching indicator, pass only its name back, and replace the original document with that service name.", "Billing"),
        ("Read the bar chart. Pass only the name of the region with the tallest bar to the next app. Append that name to the existing document, preserving the prefix.", "WEST")
    ]

    @MainActor static func main() async {
        var failed = false
        for index in jobs.indices where CommandLine.arguments.count == 1 || CommandLine.arguments.dropFirst().contains(String(index)) {
            do { try await run(index) }
            catch { print("FAIL",index,error); failed = true }
        }
        if failed { exit(1) }
    }

    @MainActor static func run(_ index: Int) async throws {
        let apps = try WorkApps()
        defer { apps.close() }
        let (goal,expected) = jobs[index]
        let source = try await apps.open("com.apple.Preview",file:apps.graphic(index == 4 ? 0 : index))
        let roundTrip = index == 3
        let append = index == 4
        let initial = roundTrip ? "Requested color: red" : (append ? "Top region: " : "Draft")
        let finalText = append ? initial + expected : expected
        let editor = try await apps.open("com.apple.TextEdit",file:apps.document(initial))
        let s = Session(plan: { input,provider in
            let proposal = try await PlannerAPI.next(input,provider:provider)
            print("Decision",proposal.operation.rawValue,proposal.target ?? -1,proposal.text ?? "-",proposal.summary)
            return proposal
        })
        s.live = true
        s.provider.local = true
        s.target = roundTrip ? editor : source
        s.destinations = roundTrip ? [source,editor] : [editor]
        s.draft = goal
        print("Task",index,([s.target!] + s.destinations).map { "\($0.name) \($0.id)" }.joined(separator:" → "))
        s.start()
        defer { s.stop() }
        let deadline = Date().addingTimeInterval(150)
        while s.phase.active && Date() < deadline {
            if s.phase == .sharing, let scene = s.scene {
                guard scene.window.hasPrefix("OpenSkyDiveTrial") else { throw Problem("Unexpected document") }
                if s.activeTarget == source && s.pixels == nil {
                    if let message = s.visionError { throw Problem(message) }
                    if !s.readingImage { s.readWindow(s.shareID,scope:.window) }
                } else {
                    if s.pixels != nil {
                        let previous = s.calls
                        s.share(s.shareID)
                        s.share(s.shareID,excluding:[0],includePixels:true)
                        guard s.phase == .sharing, s.calls == previous else { throw Problem("Image shared without full consent") }
                        print("PASS image withheld without confirmation or with excluded controls")
                    }
                    print("Plan",s.stage,scene.window,"pixels",s.pixels?.jpeg.count ?? 0)
                    s.share(s.shareID,includePixels:s.activeTarget == source)
                }
            } else if s.phase == .reviewing, let r = s.review {
                print("Model:",r.proposal.operation.rawValue,r.proposal.text ?? "",r.proposal.summary)
                // Only approve the intended data and the original project document body.
                let routeStart = roundTrip && s.stage == 0
                let payloadOK = routeStart ? r.proposal.text?.lowercased() == "red" : r.proposal.text == expected
                guard payloadOK, r.scene.window.hasPrefix("OpenSkyDiveTrial"),
                      (r.proposal.operation == .handoff && s.nextTarget == (routeStart ? source : editor)) ||
                      (s.activeTarget == editor && s.nextTarget == nil && r.proposal.operation == (append ? .append : .replace) &&
                       r.item.role == "AXTextArea" && r.item.value == initial) else {
                    throw Problem("Declined unexpected proposal")
                }
                s.approve(r.id)
                guard s.phase == .reviewing, s.review?.id == r.id else { throw Problem("Confirmation bypassed") }
                s.approve(r.id,confirmed:true)
            }
            try await Task.sleep(for:.milliseconds(100))
        }
        let result = try await Desktop().observe(editor,run:UUID())
        let liveText = result.controls.first { $0.role == "AXTextArea" }?.value
        print("Result",s.phase,"calls",s.calls,"actions",s.steps,"readback",liveText ?? "nil",s.events.last?.detail ?? "")
        guard s.phase == .delivered, s.steps == (roundTrip ? 3 : 2), s.calls == s.steps, liveText == finalText else {
            throw Problem("Did not verify delivery")
        }
        print("PASS",index,finalText)
    }
}
