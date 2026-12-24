import Foundation

struct CheckFailure: Error { let message: String }
func check(_ result: Bool, _ message: String) throws {
    if !result { throw CheckFailure(message: message) }
    print("PASS  " + message)
}

func rejects(_ body: () throws -> Void) -> Bool {
    do { try body(); return false } catch { return true }
}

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
struct Tests {
    @MainActor
    static func wait(_ session: Session, _ phase: Phase) async throws {
        for _ in 0..<500 {
            if session.phase == phase { return }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        throw CheckFailure(message: "Expected \(phase), got \(session.phase) \(session.events.last?.detail ?? "")")
    }

    @MainActor
    static func live(_ desktop: SimulatedWindow, _ model: ModelStub) -> Session {
        let session = Session(delay: 1_000_000, desktop: desktop, plan: model.next)
        session.live = true
        session.target = Target(id: 123, name: "Test", launched: nil)
        session.draft = "Increment"
        session.start()
        return session
    }

    @MainActor
    static func main() async throws {
        let installed = AppChoice.suggested()
        let editors = Session()
        editors.switchWorkspace(live:true,web:false)
        editors.draft = "unfinished Mac task"
        editors.switchWorkspace(live:true,web:true)
        try check(editors.draft.isEmpty,"switching to Web does not send a Mac draft")
        editors.draft = "private web task"
        editors.switchWorkspace(live:false,web:true)
        try check(editors.draft.isEmpty,"demo starts without real instructions")
        editors.draft = "practice only"
        editors.switchWorkspace(live:true,web:false)
        try check(editors.draft == "unfinished Mac task","closing demo restores command bar draft")
        editors.switchWorkspace(live:true,web:true)
        try check(editors.draft == "private web task","returning to Web restores only its own draft")
        editors.switchWorkspace(live:false,web:false)
        try check(editors.draft == "practice only","demo and live drafts stay separate")
        let open = Session()
        open.live = true
        let request = "去 youtube 打开 ishowspeed 的主页，用 edge"
        if let edge = installed.first(where: { $0.id == "com.microsoft.edgemac" }) {
            open.draft = request
            open.provider.endpoint = "invalid"
            open.start()
            try await wait(open,.reviewing)
            let prior = open.review!.id
            try check(open.directOpen?.page?.absoluteString == "https://www.youtube.com/@ishowspeed"
                      && open.directOpen?.inferredHandle == true && open.launchPath == edge.url.path
                      && open.calls == 0 && open.scene == nil && open.steps == 0 && open.review?.risk == .consequential,
                      "blank target Chinese Edge request previews the inferred channel locally")
            open.approve(prior)
            try check(open.phase == .reviewing && open.steps == 0,"opening needs explicit confirmation")
            open.pause()
            open.resume()
            try await wait(open,.reviewing)
            open.approve(prior,confirmed:true)
            try check(open.phase == .reviewing && open.review?.id != prior,"paused launch approval cannot open the browser")
            open.pause()
            try open.redirect("用 Edge 打开 https://example.org/guide")
            try await wait(open,.reviewing)
            try check(open.directOpen?.page?.absoluteString == "https://example.org/guide","correction replaces the old destination")
            open.stop(rejected:true)
            try check(open.directOpen == nil && open.draft == "用 Edge 打开 https://example.org/guide" && open.steps == 0,"decline restores editable draft without dispatch")
            try check(DirectOpen.match(request,apps:installed.filter{ $0 != edge }) == nil,"never silently substitute another browser")
            let spoken = DirectOpen.match("用 Edge 打开 You Tube 上 I Show Speed 的主页。",apps:installed)
            try check(spoken?.page?.absoluteString == "https://www.youtube.com/@IShowSpeed" &&
                      spoken?.handsFree == true, "spoken channel names tolerate transcription whitespace")
        }
        try check(ScreenCommand.read("往下滚动。") == .scroll(.scrollDown) &&
                  ScreenCommand.read("别往下滚动") == nil && ScreenCommand.read("scroll down and delete") == nil,
                  "local scroll requires one explicit unnegated instruction")
        try check(ScreenCommand.read("请在当前窗口圈出 Increment") == .mark("Increment") &&
                  ScreenCommand.read("帮我往下翻一页") == .scroll(.scrollDown) &&
                  ScreenCommand.read("请帮我在当前窗口里向上翻一页。") == .scroll(.scrollUp) &&
                  ScreenCommand.read("请不要往下翻一页") == nil &&
                  ScreenCommand.read("帮我往下翻一页并确认") == nil,
                  "natural single-window commands still reject negation and multiple actions")
        try check(ScreenCommand.read("圈出 Increment") == .mark("Increment") &&
                  ScreenCommand.read("留个便签：复查") == .note("复查") &&
                  ScreenCommand.read("留个便签：密码") == nil,"local screen cues and private note rejection")
        guard let safari = installed.first(where:{ $0.id == "com.apple.Safari" }) else {
            throw CheckFailure(message:"Safari missing from system choices")
        }
        let channel = DirectOpen.match("Open YouTube channel @Trial_Case in Safari",apps:installed)
        let gated = Session()
        gated.live = true
        gated.draft = "Open https://example.org/delete in Safari"
        gated.start(spoken:true)
        try await wait(gated,.reviewing)
        gated.switchWorkspace(live:false,web:false)
        try check(gated.live && gated.phase == .reviewing,"mode switching cannot bypass review")
        try check(gated.steps == 0 && gated.directOpen?.handsFree == false,"speech does not auto-open arbitrary site actions")
        gated.stop()
        try check(channel?.app == safari && channel?.inferredHandle == false &&
                  channel?.page?.absoluteString == "https://www.youtube.com/@Trial_Case","explicit channel and browser with original case")
        try check(DirectOpen.match("请帮我打开计算器",apps:installed)?.app.id == "com.apple.calculator" &&
                  DirectOpen.match("Open https://www.apple.com in Safari",apps:installed)?.app == safari,"named app and HTTPS address from empty selection")
        let bare = DirectOpen.match("请帮我在 Safari 浏览器里打开 github.com",apps:installed)
        try check(bare?.app == safari && bare?.page?.absoluteString == "https://github.com" &&
                  DirectOpen.match("用 Safari 打开 example.org",apps:installed)?.page?.absoluteString == "https://example.org",
                  "explicit bare domains use HTTPS and the requested browser")
        let unsafe = ["不要用 Safari 打开 https://example.org", "用 Safari 打开 https://example.org 然后发邮件",
                      "请用 Safari 打开 example.org/action","Visit example.org?x=1 in Safari","用 Safari 打开 name@example.org",
                      "用 Safari 打开 example.org:444","在 Safari 浏览器中打开 127.0.0.1","用 Safari 打开 xn--demo.org",
                      "open https://name@example.org in Safari", "Open https://example.org/?key=test in Safari",
                      "Open http://example.org in Safari", "Open file:///test in Safari", "open https://example.org/%0a in Safari",
                      "用 Safari 打开 https://example.org/../a", "用 Safari 打开 https://example.org/\u{202E}test", "Open Safari and Chrome"]
        try check(unsafe.allSatisfy({DirectOpen.match($0,apps:installed) == nil}),"no direct launch for negated, multi-step or unsafe input")
        let pinned = Session(desktop:SimulatedWindow())
        pinned.live = true
        pinned.target = Target(id:123,name:"Test",launched:nil)
        pinned.draft = "Open Safari"
        pinned.start()
        try await wait(pinned,.sharing)
        try check(pinned.directOpen == nil && pinned.scene?.app == "Test", "direct launch never overrides a pinned target")
        pinned.stop()
        pinned.target = nil
        pinned.draft = "Describe the controls in Calculator"
        pinned.start()
        try await wait(pinned,.sharing)
        try check(pinned.scene?.app == "App chooser" && pinned.scene?.controls.allSatisfy({ $0.openApp == true }) == true &&
                  pinned.calls == 0 && pinned.activeTarget == nil && !pinned.canContinueLocally,
                  "unbound control task only previews app choices before any planner call")
        pinned.stop()
        let demo = Session(delay: 2_000_000)
        demo.extended = true
        demo.extendedMinutes = 75
        demo.draft = "Write a note titled Road trip: Pack a camera."
        demo.start()
        try await wait(demo, .reviewing)
        try check(demo.minutes==5 && !demo.longRun && demo.maxSteps==10, "demo never inherits local extended budget")
        try check(ActionPace.fast.delay < ActionPace.balanced.delay && ActionPace.balanced.delay < ActionPace.deliberate.delay,
                  "auto pacing changes only the pre-action delay")
        try check(demo.note == Note() && demo.review?.proposal.text == "Road trip", "approval required before first edit")
        demo.pause()
        demo.approve(demo.review?.id ?? UUID())
        try check(demo.review == nil && demo.note == Note() && demo.phase == .paused, "pause invalidates review")
        demo.resume()
        try await wait(demo, .reviewing)
        demo.approve(demo.review?.id ?? UUID())
        demo.approve(demo.review?.id ?? UUID())
        try await wait(demo, .reviewing)
        try check(demo.note == Note(title: "Road trip") && demo.steps == 1, "one approval allows only one edit")
        demo.approve(demo.review?.id ?? UUID())
        try await wait(demo, .finished)
        let expected = Note(title: "Road trip", body: "Pack a camera.")
        try check(demo.note == expected && demo.steps == 2, "observed result after second edit")
        demo.draft = "Append Keep this."
        demo.start()
        try await wait(demo, .reviewing)
        try check(demo.review?.proposal.text == "Pack a camera.\nKeep this.", "append uses current content")
        demo.stop(rejected: true)
        try check(demo.note == expected && demo.review == nil, "decline preserves old note")
        demo.draft = "Clear note"
        demo.start()
        demo.stop()
        try await Task.sleep(nanoseconds: 10_000_000)
        try check(demo.phase == .stopped && demo.note == expected, "stop cancels observation")
        demo.draft = String(repeating: "a", count: 4001)
        demo.start()
        try check(demo.phase == .failed, "oversized request blocked")

        try check(ControlPolicy.protected(role: "AXTextField", subrole: "AXSecureTextField")
                  && ControlPolicy.protected(role: "AXPasswordField", subrole: ""), "protected roles and subroles skipped")
        try check(!ControlPolicy.canReplace(role: "AXTextField", current: nil)
                  && !ControlPolicy.canReplace(role: "AXTextArea", current: String(repeating: "a", count: 401))
                  && ControlPolicy.canReplace(role: "AXTextField", current: ""), "unreadable or truncated values cannot be overwritten")
        let scene = expected.scene
        let write = Review(risk:.consequential,proposal:Proposal(operation:.replace,target:1,text:String(repeating:"x",count:400),summary:"Write result"),
                           item:scene.controls[0],scene:scene)
        let clipped = Control(id:1,role:"Title",label:"Title",value:write.proposal.text!,press:false,replace:false)
        try check(!ResultCheck.verified(write,after:SceneState(app:scene.app,window:scene.window,controls:[clipped],truncated:true)),
                  "clipped or unreadable field cannot verify a write from its prefix")
        let field = Control(id:1,role:"AXTextField",label:"Name",value:"abc",press:false,replace:true,canFocus:true,identity:UUID())
        let toggle = Control(id:2,role:"AXCheckBox",label:"Show legend",value:"0",press:false,replace:false,checked:false,identity:UUID())
        let slider = Control(id:3,role:"AXSlider",label:"Zoom",value:"25",press:false,replace:false,limits:[0,100],identity:UUID())
        let form = SceneState(app:"Lab",window:"Form",controls:[field,toggle,slider],truncated:false)
        let suffix = Proposal(operation:.append,target:1,text:" XYZ",summary:"append")
        let change = try Runtime().review(suffix,item:field,scene:form,live:true)
        try check(change.risk == .consequential && suffix.finalValue(for:field) == "abc XYZ","append reviews the complete result before replacing existing text")
        try check(rejects { _ = try Proposal(operation:.append,target:1,text:String(repeating:"a",count:3998),summary:"too long").validate(in:form) },
                  "append size bound includes the old value")
        try check(rejects { _ = try Policy.check(Proposal(operation:.append,target:1,text:"@example.com",summary:"split"),field,in:form) },
                  "sensitive data spanning current value and suffix blocked")
        let checkBox = Proposal(operation:.check,target:2,summary:"show")
        let boxReview = try Runtime().review(checkBox,item:toggle,scene:form,live:true)
        try check(boxReview.risk == .consequential && ResultCheck.matchesGoal("Check the Show legend checkbox.",boxReview)
                  && !ResultCheck.matchesGoal("Check the Show legend checkbox and save.",boxReview),"checkbox consent and exact goal boundary")
        try check([Operation.press,.uncheck,.focus,.nextField,.previousField].allSatisfy { op in
            rejects { _ = try Proposal(operation:op,target:2,summary:"wrong").validate(in:form) }
        },"checkbox cannot be blindly toggled or addressed as a field")
        try check(["-1","101","25","nan","inf","abc"].allSatisfy { number in
            rejects { _ = try Proposal(operation:.setSlider,target:3,text:number,summary:"wrong").validate(in:form) }
        },"slider rejects invalid, non-finite, out-of-range and duplicate values")
        let sliderReview = try Runtime().review(Proposal(operation:.setSlider,target:3,text:"40",summary:"set"),item:slider,scene:form,live:true)
        try check(sliderReview.risk == .consequential && ResultCheck.matchesGoal("Set Zoom to 40.",sliderReview),"slider goal and explicit confirmation")
        let formData = try JSONEncoder().encode(form)
        try check(!String(decoding:formData,as:UTF8.self).contains(field.identity!.uuidString),"AX object identities never transmitted")
        var replaced = field
        replaced.identity = UUID()
        let rebuilt = SceneState(app:"Lab",window:"Form",controls:[replaced,toggle,slider],truncated:false)
        var writes = Runtime()
        writes.record(change)
        try check(writes.reconcile(rebuilt,request:"Append XYZ to Name")?.uncertainWrite == true,"lost original control prevents continuing an uncertain write")
        try check(rejects { _ = try writes.review(suffix,item:replaced,scene:rebuilt,live:true) },
                  "object recreation cannot reset duplicate-action protection")
        let invalid = [
            Proposal(operation: .press, target: 2, summary: "press read-only"),
            Proposal(operation: .replace, target: 1, summary: "missing text"),
            Proposal(operation: .replace, target: 9, text: "a", summary: "unknown id"),
            Proposal(operation: .replace, target: 1, text: "ab\u{0}cd", summary: "control code"),
            Proposal(operation: .done, target: 1, summary: "unexpected target")
        ]
        try check(invalid.allSatisfy { p in rejects { _ = try p.validate(in: scene) } }, "malformed and disallowed proposals rejected")
        let provider = Provider(endpoint: "http://127.0.0.1:1234/v1/chat/completions", model: "test-model", key: "synthetic-test")
        let input = PlannerAPI.Input(request: "Hello", scene: scene, history: [])
        let req = try PlannerAPI.request(for: input, provider: provider)
        let body = String(decoding: req.httpBody!, as: UTF8.self)
        try check(req.httpMethod == "POST" && req.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic-test"
                  && body.contains("test-model") && body.contains("Pack a camera.") && !body.contains("synthetic-test"),
                  "provider payload contains observation and model, key only in header")
        try check(["http://example.com/v1", "https://bad:auth@example.com/api", "file:///tmp/path",
                   "http://localhost.evil.test/api", "https://example.com/api?token=x"].allSatisfy { Provider(endpoint: $0).url == nil },
                  "unsafe endpoint forms rejected")
        let response = #"{"choices":[{"message":{"content":"{\"operation\":\"press\",\"target\":2,\"summary\":\"Next\"}"}}]}"#
        let parsed = try PlannerAPI.decode(Data(response.utf8))
        try check(parsed.operation == .press && parsed.target == 2, "Chat Completions response decoded")
        try check(rejects { _ = try PlannerAPI.decode(Data(response.replacingOccurrences(of: "press", with: "shell").utf8)) },
                  "unknown operation blocked")
        try check(rejects { _ = try PlannerAPI.decode(Data("bad".utf8)) }, "malformed provider reply blocked")

        let window = SimulatedWindow(), model = ModelStub()
        let s = live(window, model)
        try await wait(s, .sharing)
        try check(await model.inputs.isEmpty, "no model call before sharing consent")
        s.share(s.shareID)
        try await wait(s, .reviewing)
        try check(await window.applied == 0, "no live press before approval")
        s.approve(s.review?.id ?? UUID())
        try await wait(s, .sharing)
        s.share(s.shareID)
        try await wait(s, .unverified)
        let calls = await model.inputs
        try check(await window.applied == 1 && calls.count == 2 && calls.last?.history.count == 1
                  && calls.last?.scene.controls.first?.value == "1", "live driver reobserves and sends history after approval")
        let changed = live(window, model)
        try await wait(changed, .sharing)
        changed.share(changed.shareID)
        try await wait(changed, .reviewing)
        await window.mutate()
        changed.approve(changed.review?.id ?? UUID())
        try await wait(changed, .failed)
        try check(await window.applied == 1, "stale-window driver rejection ends run without retry")
        let slow = ModelStub()
        await slow.setLate()
        let canceled = live(window, slow)
        try await wait(canceled, .sharing)
        canceled.share(canceled.shareID)
        try await Task.sleep(nanoseconds: 15_000_000)
        canceled.stop()
        try await Task.sleep(nanoseconds: 150_000_000)
        try check(canceled.review == nil && canceled.phase == .stopped, "late model reply ignored after stop")
        let endless = ModelStub()
        await endless.repeatActions()
        let limited = live(window, endless)
        try await wait(limited, .sharing)
        limited.share(limited.shareID)
        for _ in 0..<Session.limit {
            try await wait(limited, .reviewing)
            limited.approve(limited.review?.id ?? UUID())
            try await wait(limited, .sharing)
            limited.share(limited.shareID)
        }
        try await wait(limited, .failed)
        try check(limited.steps == Session.limit && limited.events.last!.detail.contains("limit"), "10-action limit")
        await window.freeze()
        let stuck = live(window, endless)
        try await wait(stuck, .sharing)
        stuck.share(stuck.shareID)
        try await wait(stuck, .reviewing)
        stuck.approve(stuck.review?.id ?? UUID())
        try await wait(stuck, .sharing)
        stuck.share(stuck.shareID)
        try await wait(stuck, .failed)
        try check(stuck.steps == 1 && stuck.events.last!.detail.contains("same action"), "repeat on unchanged view blocked")

        let budgetModel = ModelStub()
        let budget = live(SimulatedWindow(), budgetModel)
        for _ in 0..<Session.callLimit {
            try await wait(budget,.sharing)
            budget.share(budget.shareID)
            try await wait(budget,.reviewing)
            budget.pause()
            budget.resume()
        }
        try await wait(budget,.failed)
        try check(await budgetModel.inputs.count == 14 && budget.steps == 0, "pause cycles cannot exceed call limit")
        let excludedModel = ModelStub()
        let excluded = live(SimulatedWindow(),excludedModel)
        try await wait(excluded,.sharing)
        excluded.share(excluded.shareID,excluding:[2])
        try await wait(excluded,.failed)
        try check(await excludedModel.inputs[0].scene.controls.isEmpty && excluded.steps == 0, "excluded controls neither shared nor actionable")
        try check(ResultCheck.end(Proposal(operation:.done,summary:"Blocked. No editable target available."),practice:false) == .blocked,
                  "legacy blocked response cannot report success")
        try check(ResultCheck.end(Proposal(operation:.completed,summary:"Finished"),practice:false) == .unverified,
                  "model completion alone is not verified")
        let save = Control(id:1,role:"AXButton",label:"Save",value:"",press:true,replace:false)
        let saveAction = Proposal(operation:.press,target:1,summary:"Just look")
        let saveView = SceneState(app:"Lab",window:"test",controls:[save],truncated:false)
        let risk = try Policy.check(saveAction,save,in:saveView)
        try check(risk == .consequential, "risk derived from actual control, independent of model summary")
        let duplicate = Control(id:2,role:save.role,label:save.label,value:"",press:true,replace:false)
        try check(rejects { _ = try Policy.check(saveAction,save,in:SceneState(app:"Lab",window:"test",controls:[save,duplicate],truncated:false)) },
                  "ambiguous same-name controls refused")
        try check(!Policy.allowedApp("Terminal") && Policy.sensitive("private@example.com") && Policy.sensitive("API key"),"protected applications and common sensitive patterns blocked")
        var run = Runtime()
        let one = try run.review(saveAction,item:save,scene:saveView,live:true)
        run.record(one)
        let two = try run.review(saveAction,item:duplicate,scene:scene,live:true)
        run.record(two)
        try check(rejects { _ = try run.review(saveAction,item:save,scene:saveView,live:true) }, "A-B-A loop detected")

        let approved = Target(id:456,name:"Destination",launched:nil)
        let passage = Proposal(operation:.handoff,text:"Maple",summary:"Carry room name")
        try check(rejects { _ = try passage.validate(in:scene) }, "cannot leave single-app mode by model request")
        var forged = passage
        forged.target = 99
        try check(rejects { _ = try forged.validate(in:scene,next:approved) }, "model cannot supply a destination process")
        let transferItem = try passage.validate(in:scene,next:approved)!
        let transferRisk = try Policy.check(passage,transferItem,in:scene)
        try check(transferRisk == .consequential, "handoffs always require additional confirmation")
        var sensitive = passage
        sensitive.text = "personal@example.com"
        try check(rejects { _ = try Policy.check(sensitive,transferItem,in:scene) }, "sensitive handoff rejected")
        let routeWindow = SimulatedWindow()
        let routed = Session(delay:1_000_000,desktop:routeWindow,plan:{ _,_ in passage })
        routed.live = true
        routed.draft = "Copy room"
        routed.target = Target(id:789,name:"Source",launched:nil)
        routed.destinations = [approved]
        routed.start()
        try await wait(routed,.sharing)
        routed.destinations = [Target(id:777,name:"Changed",launched:nil)]
        routed.share(routed.shareID)
        try await wait(routed,.reviewing)
        let ticket = routed.review!.id
        routed.approve(ticket)
        try check(routed.phase == .reviewing && routed.nextTarget == approved,"route frozen and unconfirmed switch blocked")
        await routeWindow.mutate()
        routed.approve(ticket,confirmed:true)
        try await wait(routed,.failed)
        try check(await routeWindow.applied == 0,"source drift blocks switch before dispatch")
        let sample = Data([255,216,255,217])
        let bounds = CGRect(x:100,y:100,width:800,height:600)
        let img = VisualFrame(jpeg:sample,bounds:bounds,scope:.window)
        try check(img.region(for:CGRect(x:500,y:250,width:80,height:60)) == [500,250,100,100], "Retina-independent normalized visual coordinates")
        var visual = PlannerAPI.Input(request:"Look",scene:scene,history:[],image:img)
        let raw = try JSONEncoder().encode(visual)
        let packet = try PlannerAPI.request(for:visual,provider:provider)
        try check(!String(decoding:raw,as:UTF8.self).contains("jpeg") &&
                 String(decoding:packet.httpBody!,as:UTF8.self).contains("image_url"), "only explicit multimodal request embeds image")
        let windowImage = VisualFrame(jpeg:sample,bounds:bounds,scope:.window,windowID:77)
        let click = Proposal(operation:.click,summary:"Test point",points:[250,500])
        let mouse = try click.validate(in:scene,image:windowImage)!
        let riskPointer = try Policy.check(click,mouse,in:scene)
        try check(riskPointer == .consequential,"pointer needs explicit confirmation")
        let path = try PointerPath(click,frame:windowImage)
        try check(path.points == [CGPoint(x:300,y:400)],"normalize against actual window origin and size")
        try check(rejects { _ = try click.validate(in:scene) } && rejects { _ = try click.validate(in:scene,image:img) },
                  "no pointer without an approved identified window")
        try check([[-1,200],[500,1001],[400,10],[250],[100,100,200,200]].allSatisfy { coord in
            rejects { _ = try Proposal(operation:.click,summary:"bad",points:coord).validate(in:scene,image:windowImage) }
        },"reject outside window, title bar and malformed click")
        try check(rejects { _ = try Proposal(operation:.drag,summary:"bad",points:[200,200,200,200]).validate(in:scene,image:windowImage) },
                  "reject empty drag")
        try check(rejects { _ = try Proposal(operation:.openApp,target:1,summary:"bad").validate(in:scene) }
                  && rejects { _ = try Proposal(operation:.switchWindow,target:2,summary:"bad").validate(in:scene) },
                  "app and window actions require explicit navigation choices")
        try check(rejects { _ = try Proposal(operation:.replace,target:1,text:"A",summary:"bad",points:[100,100]).validate(in:scene,image:windowImage) },
                  "no smuggled coordinates on a field write")
        visual.image = VisualFrame(jpeg:sample,bounds:bounds,scope:.display)
        try check(rejects { _ = try click.validate(in:scene,image:visual.image) },"no full display pointer actions")
        try check(rejects { _ = try PlannerAPI.request(for:visual,provider:provider) },"no full-display network upload")
        let box = Control(id:7,role:"Web details",label:"Catalog",value:"Closed",press:false,replace:false,expand:true)
        let expand = Proposal(operation:.expand,target:7,summary:"Open")
        let allow = try Runtime().review(expand,item:box,scene:scene,live:true)
        try check(Policy.automatic(allow,web:true) && !Policy.automatic(allow,web:false),"web expansion restricted to web workspace")
        let menu = Control(id:8,role:"Web button",label:"Show menu",value:"",press:true,replace:false)
        let files = Control(id:9,role:"Web link",label:"Files",value:"/files",press:true,replace:false)
        let bins = Control(id:10,role:"Web link",label:"Files (archived)",value:"/old",press:true,replace:false)
        func literal(_ request:String, _ history:[Turn]=[], _ controls:[Control]?=nil) -> Int? {
            LocalModel.requestedPress(.init(request:request,scene:SceneState(app:"Tandem Web",window:"Web",
                controls:controls ?? [menu,files,bins],truncated:false),history:history))
        }
        let ordered = "Press Show menu. Click the Files link. Press Show menu again."
        let firstClick = Turn(operation:.press,label:"Press “Show menu” · #8",result:"Dispatched")
        let secondClick = Turn(operation:.press,label:"Press “Files” · #9",result:"Dispatched")
        try check(literal(ordered)==8 && literal(ordered,[firstClick])==9 && literal(ordered,[firstClick,secondClick])==8,
                  "literal controls follow the request order, including repeated menus")
        try check(literal("Press Files (archived).")==10 && literal("点击 Files。")==9,
                  "escaped labels, longest match and multilingual button instructions")
        try check(literal("Don't press Files. Press Show menu.")==8 && literal("Do not click Files.")==nil,
                  "negative instructions do not force a target")
        try check(literal("Press Files.",[],[files,files])==nil && literal("Click Files.\nUser update (overrides earlier instructions): wait")==nil,
                  "ambiguous or superseded click does not constrain a new decision")
        let sort = Control(id:11,role:"Web select",label:"Sort",value:"Newest",press:false,replace:false,options:["Newest","Oldest"])
        try check(LocalModel.hasRequestedOption(sort,request:"Choose Newest in Sort") &&
                    !LocalModel.hasRequestedOption(sort,request:"Choose Oldest instead of Newest"),
                  "skip an already selected option while retaining corrections")
        try check(LocalModel.compactNavigation([.expand,.reveal],previous:.expand,explicitlyRequested:true) &&
                    !LocalModel.compactNavigation([.expand],previous:nil,explicitlyRequested:true) &&
                    !LocalModel.compactNavigation([],previous:.expand,explicitlyRequested:true),
                  "compact output only during repeated requested navigation")
        try check([Operation.press,.append,.choose,.replace,.check,.click,.drag].allSatisfy {
            !LocalModel.compactNavigation([.expand,$0],previous:.reveal,explicitlyRequested:true)
        }, "compact output cannot cover consequential operations")
        try check(rejects { _ = try Proposal(operation:.completed,summary:" ").validate(in:scene) }
            && rejects { _ = try Proposal(operation:.press,target:1,summary:"",plan:"pending").validate(in:scene) },
            "invalid terminal and action summaries are still refused")
        var extended = Runtime(extended:true)
        for n in 1...100 {
            let current = n == 1 ? scene : SceneState(app:scene.app,window:"Step \(n)",controls:[box],truncated:false)
            let step = try extended.review(expand,item:box,scene:current,live:true)
            extended.record(step)
            _ = extended.reconcile(current,request:"Read")
            if n == 16 {
                let context = extended.input(request:"Read",snapshot:current,plan:nil,visual:nil,omitted:[])
                try check(context.history.count == 9 && context.history[0].result.contains("8 earlier") &&
                          extended.history.count == 16, "bounded long-task context retains full ledger")
                try check(rejects { _ = try extended.review(expand,item:box,scene:scene,live:true) },
                          "cannot replay action after context rolls over")
            }
        }
        let last = SceneState(app:scene.app,window:"New page",controls:[box],truncated:false)
        try check(extended.maxCalls == 120 && rejects { _ = try extended.review(expand,item:box,scene:last,live:true) },
                  "extended run stops before action 101")
        let danger = Control(id:8,role:"Web details",label:"Delete",value:"Closed",press:false,replace:false,expand:true)
        let deny = try Runtime().review(Proposal(operation:.expand,target:8,summary:"safe"),item:danger,scene:scene,live:true)
        try check(!Policy.automatic(deny,web:true),"planner cannot override risky labels")
        for op: Operation in [.replace,.append,.click,.press,.check,.choose,.drag,.dragAcross,.switchWindow,.openApp,.handoff] {
            let r = Review(risk:.regular,proposal:Proposal(operation:op,summary:"safe"),item:box,scene:scene)
            try check(!Policy.automatic(r,web:false) && !Policy.automatic(r,web:true),"never auto "+op.rawValue)
        }
        try check(rejects { _ = try Proposal(operation:.dragAcross,summary:"bad",points:[100,500,200,500]).validate(in:scene,image:windowImage) },
                  "cross-window drag requires separate dual approval")
        try check(WebDesk.site(URL(string:"http://example.com")) == nil && WebDesk.site(URL(string:"https://example.com")) == "https://example.com", "web workspace requires HTTPS")
    }
}
