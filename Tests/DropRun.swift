import AppKit
@main enum DropRun {
    @MainActor static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let s = Session()
        func target(_ arg:String) -> Target {
            let app = NSRunningApplication(processIdentifier:Int32(arg)!)!
            precondition(app.executableURL?.lastPathComponent == "DropApp")
            return Target(id:app.processIdentifier,name:app.localizedName!,launched:app.launchDate)
        }
        let src = target(CommandLine.arguments[1]), dst = target(CommandLine.arguments[2])
        s.live = true
        s.provider.local = true
        s.target = src
        if src != dst { s.destinations = [dst] }
        s.draft = "Drag the red tile in Source onto the blue tile in Receiver."
        s.start()
        do {
            for _ in 0..<80 where s.phase == .observing { try await Task.sleep(for:.milliseconds(100)) }
            guard s.phase == .sharing, s.scene?.window == "Source" else { throw Problem("No source") }
            s.inspectDrop(s.shareID)
            while s.readingImage { try await Task.sleep(for:.milliseconds(100)) }
            guard let w = s.dropWindows.first(where:{ $0.title == "Receiver" }) else { throw Problem("No receiver") }
            s.inspectDrop(s.shareID,to:w)
            while s.readingImage { try await Task.sleep(for:.milliseconds(100)) }
            guard s.dropPair != nil else { throw Problem("No frames") }
            s.planDrop(s.shareID)
            while s.phase == .planning { try await Task.sleep(for:.milliseconds(100)) }
            guard let r = s.review, r.risk == .consequential, let points = r.proposal.points,
                  points.allSatisfy({ (380...620).contains($0) }) else { throw Problem("Wrong points") }
            print("Actual model",r.proposal)
            s.approve(r.id)
            guard s.phase == .reviewing, s.adjustPointer(r.id,points:points) else { throw Problem("No review") }
            s.approve(r.id,confirmed:true)
            guard s.phase == .reviewing, let final = s.review else { throw Problem("Approval reused") }
            for _ in 0..<120 {
                if CGEventSource.secondsSinceLastEventType(.hidSystemState,eventType:.mouseMoved)>2 { break }
                try await Task.sleep(for:.milliseconds(200))
            }
            s.approve(final.id,confirmed:true)
            while s.phase.active { try await Task.sleep(for:.milliseconds(150)) }
            try await Task.sleep(for:.milliseconds(500))
            guard s.steps == 1, try await DropWindow.list(dst,excluding:r.scene).contains(where:{ $0.title == "Received Marigold" }) else { throw Problem("No native drop receipt") }
            print("PASS local model + real NSDraggingSession + independent receiver receipt",src.id,dst.id)
        } catch {
            print("FAIL",error,s.visionError ?? "")
            for e in s.events { print(e.title,e.detail) }
            exit(1)
        }
    }
}
