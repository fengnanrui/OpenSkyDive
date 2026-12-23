import Foundation
actor Slow: WindowDriver {
    var count = 0
    var entered = false
    let accept: Bool
    init(accept: Bool) { self.accept = accept }
    func observe(_ target: Target, run: UUID) -> SceneState { Note(title: String(count)).scene }
    func apply(_ proposal: Proposal, target: Target, run: UUID, expected: SceneState) throws {
        entered = true
        Thread.sleep(forTimeInterval: 0.16)
        if !accept { try Task.checkCancellation() }
        count += 1
    }
    func forget(_ run: UUID) {}
}
@main enum Interrupt {
    @MainActor static func main() async throws {
        for accept in [false,true] {
            let d = Slow(accept: accept)
            let s = Session(desktop:d, plan: { input,_ in
                precondition(input.history.count == (input.scene.controls[0].value == "0" ? 0 : 1))
                return Proposal(operation:.replace,target:1,text:input.history.isEmpty ? "1" : "2",summary:"Increment")
            })
            s.live = true
            s.target = Target(id:123, name:"Test", launched:nil)
            s.draft = "Increment"
            s.start()
            try await Task.sleep(for:.milliseconds(60))
            let old = s.shareID
            s.share(old)
            try await Task.sleep(for:.milliseconds(60))
            let review = s.review!.id
            s.approve(review)
            precondition(s.phase == .reviewing)
            s.approve(review, confirmed:true)
            try await Task.sleep(for:.milliseconds(50))
            s.pause()
            try await Task.sleep(for:.milliseconds(200))
            let count = await d.count
            let entered = await d.entered
            precondition(entered && count == (accept ? 1 : 0) && s.phase == .paused && s.steps == count)
            s.resume()
            try await Task.sleep(for:.milliseconds(50))
            s.share(old)
            precondition(s.phase == .sharing)
            s.share(s.shareID)
            try await Task.sleep(for:.milliseconds(50))
            s.approve(review,confirmed:true)
            precondition(s.phase == .reviewing)
            print("PASS interrupted dispatch",accept,"actual",count,"steps",s.steps,"stale tokens rejected")
            s.stop()
        }
        let input = PlannerAPI.Input(request:"Test",scene:Note().scene,history:[])
        for path in ["valid","large","redirect"] {
            let url = "http://127.0.0.1:\(CommandLine.arguments[1])/\(path)"
            do {
                let p = try await PlannerAPI.next(input,provider:Provider(endpoint:url))
                precondition(path == "valid" && ResultCheck.end(p,practice:false) == .blocked)
            } catch let e as Problem {
                precondition((path == "large" && e.message.contains("too large")) || (path == "redirect" && e.message.contains("302")))
            }
            print("PASS real URLSession",path)
        }
    }
}
