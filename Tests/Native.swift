import AppKit

@main enum Native {
    static func main() async throws {
        let pid = Int32(CommandLine.arguments[1])!
        guard let running = NSRunningApplication(processIdentifier:pid), let name = running.localizedName,
              running.executableURL?.lastPathComponent == "Lab" else { throw Problem("Test target not running") }
        let target = Target(id:pid, name:name, launched:running.launchDate)
        let driver = Desktop(), run = UUID()
        var snapshot = try await driver.observe(target,run:run)
        for item in snapshot.controls {
            print(item.id,item.role,item.label,item.value.prefix(20),item.press,item.replace)
        }
        precondition(!snapshot.controls.contains { $0.value.contains("ShouldNever") || $0.value.contains("@") })
        guard let text = snapshot.controls.first(where: {$0.value == "Before" && $0.replace}),
              let button = snapshot.controls.first(where: {$0.label == "Increment" && $0.press}) else {
            print("FAIL missing controls")
            exit(1)
        }
        func act(_ op: Operation, _ id: Int, _ value: String? = nil) async throws -> SceneState {
            try await driver.apply(Proposal(operation:op,target:id,text:value,summary:"Lab"),target:target,run:run,expected:snapshot)
            try await Task.sleep(for:.milliseconds(270))
            return try await driver.observe(target,run:run)
        }
        guard let bar = snapshot.controls.first(where: { $0.scroll == true }) else { throw Problem("No scrollbar") }
        snapshot = try await act(.scrollDown,bar.id)
        print("scroll", snapshot.controls.first(where: { $0.scroll == true })?.value ?? "-")
        guard snapshot.controls.first(where: { $0.scroll == true })?.value != bar.value else { throw Problem("Scroll unchanged") }
        snapshot = try await act(.scrollUp,bar.id)
        snapshot = try await act(.activate,0)
        guard running.isActive else { throw Problem("activate failed") }
        snapshot = try await act(.nextField,text.id)
        print("focus",snapshot.controls.filter { $0.focused == true }.map { $0.label })
        guard snapshot.controls.contains(where: { $0.label == "Subtitle" && $0.focused == true }) else { throw Problem("focus unchanged") }
        print("PASS real scroll, app switch and Tab")
        func verify(_ op: Operation, _ label: String, _ value: String? = nil) async throws {
            guard let item = snapshot.controls.first(where:{ $0.label == label && $0.actions.contains(op) }) else {
                throw Problem("Missing action \(op) on \(label)")
            }
            let proposal = Proposal(operation:op,target:item.id,text:value,summary:"Local AX test")
            let review = try Runtime().review(proposal,item:item,scene:snapshot,live:true)
            snapshot = try await act(op,item.id,value)
            guard ResultCheck.verified(review,after:snapshot) else { throw Problem("Cannot verify \(op)") }
            print("PASS real",op,label)
        }
        let subtitle = snapshot.controls.first(where:{ $0.label == "Subtitle" })!
        snapshot = try await act(.previousField,subtitle.id)
        guard snapshot.controls.contains(where: { $0.label == "Title" && $0.focused == true }) else { throw Problem("Reverse Tab failed") }
        print("PASS Shift-Tab to Title")
        try await verify(.focus,"Subtitle")
        try await verify(.append,"Title"," notes")
        guard snapshot.controls.contains(where: { $0.label == "Title" && $0.value == "Before notes" }) else { throw Problem("Lost prefix") }
        try await verify(.check,"Show legend")
        try await verify(.uncheck,"Show legend")
        try await verify(.setSlider,"Zoom","60")
        let first = snapshot
        snapshot = try await act(.replace,text.id,"After")
        precondition(snapshot.controls.contains { $0.value == "After" })
        do {
            try await driver.apply(Proposal(operation:.press,target:button.id,summary:"Stale"),target:target,run:run,expected:first)
            fatalError("Accepted stale snapshot")
        } catch is Problem {}
        snapshot = try await act(.press,button.id)
        precondition(snapshot.controls.contains { $0.value == "Count 1" })
        let prior = Review(risk:.consequential,proposal:Proposal(operation:.replace,target:text.id,text:"After",summary:"Write title"),
                           item:first.controls.first(where: { $0.id == text.id })!,scene:first)
        guard let rebuilt = snapshot.controls.first(where: { $0.id == text.id }),
              rebuilt.label == text.label, rebuilt.value == "After", rebuilt.path == text.path else {
            throw Problem("Fixture failed to recreate identical field")
        }
        guard !ResultCheck.verified(prior,after:snapshot) else {
            print("FAIL accepted a different AX object with identical index, role, label, path and text")
            exit(1)
        }
        print("PASS replacement AX object rejected as readback evidence")
        let recognized = try await WindowVision.read(target:target,scene:snapshot)
        guard recognized.localizedCaseInsensitiveContains("Increment") || recognized.localizedCaseInsensitiveContains("Count") else { throw Problem("OCR failed") }
        print("PASS ScreenCaptureKit selected window and Vision recognition")
        let session = Session()
        session.provider.local = true
        session.live = true
        session.target = target
        func planAndVerify(_ request: String, _ label: String, _ op: Operation, _ text: String? = nil) async throws {
            session.draft = request
            session.start()
            for _ in 0..<800 {
                if session.phase == .sharing {
                    guard session.calls == 0 else { throw Problem("Missing readback evidence") }
                    session.share(session.shareID)
                } else if session.phase == .reviewing {
                    print("review",session.review!.proposal)
                    guard let r = session.review, r.item.label == label, r.proposal.text == text, r.proposal.operation == op else {
                        throw Problem("Unexpected model proposal for " + request)
                    }
                    session.approve(r.id,confirmed:true)
                } else if !session.phase.active { break }
                try await Task.sleep(for:.milliseconds(100))
            }
            guard session.phase == .finished, session.steps == 1 else {
                print("FAIL model loop",session.phase,session.events.last?.detail ?? "")
                exit(1)
            }
            print("PASS local planner + approved AX + readback",request)
        }
        try await planAndVerify("Replace the Title field with just the word Orchid.","Title",.replace,"Orchid")
        try await planAndVerify("Check the Show legend checkbox.","Show legend",.check)
        try await planAndVerify("Set the Zoom slider to 35.","Zoom",.setSlider,"35")
        let observed = try await driver.observe(target,run:run)
        guard observed.controls.contains(where: { $0.label == "Title" && $0.value == "Orchid" }),
              observed.controls.contains(where: { $0.label == "Show legend" && $0.checked == true }),
              observed.controls.contains(where: { $0.label == "Zoom" && Double($0.value) == 35 }) else {
            print("FAIL model loop")
            exit(1)
        }
        print("PASS real Apple model to AX to verified observation")
        print("PASS real cross-process AX read, sensitive filter, replace, stale rejection and press")

        // A field can retain an extra suffix not present in the 400-character AX preview.
        snapshot = observed
        let prefix = String(repeating:"x",count:400)
        let approved = Review(risk:.consequential,
                              proposal:Proposal(operation:.replace,target:text.id,text:prefix,summary:"Check prefix"),
                              item:observed.controls.first(where: { $0.id == text.id })!,scene:observed)
        let longer = try await act(.replace,text.id,prefix + "!")
        guard longer.truncated, longer.controls.contains(where: { $0.id == text.id && $0.value == prefix }),
              !ResultCheck.verified(approved,after:longer) else { throw Problem("Wrong verification for clipped AX field") }
        print("PASS real 401-character AX field cannot verify a matching 400-character prefix")
    }
}
