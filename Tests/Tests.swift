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
    var partial = false
    func truncate() { partial = true }
    func mutate() { changed = true }
    func freeze() { frozen = true }
    func observe(_ target: Target, run: UUID) -> SceneState {
        SceneState(app: target.name, window: "Sample", controls: [
            Control(id: 2, role: "AXButton", label: changed ? "Other" : "Increment",
                    value: frozen ? "0" : String(applied), press: true, replace: false)
        ], truncated: partial)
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
            let fill = DirectOpen.match("打开edge浏览器，访问baidu.com。搜索框输入测试",apps:installed)
            try check(fill?.app == edge && fill?.page?.absoluteString == "https://www.baidu.com/" &&
                      fill?.handsFree == true, "Edge plus Baidu plus fill goes straight to the site, never the previous tab")
            let search = DirectOpen.match("进入 Edge，进入 YouTube，搜索 测试",apps:installed)
            try check(search?.app == edge && search?.page?.absoluteString == "https://www.youtube.com/results?search_query=%E6%B5%8B%E8%AF%95" &&
                      search?.handsFree == true, "Edge plus YouTube search builds one explicit destination")
            try check(fill?.search?.term == "测试" && fill?.search?.fillOnly == true &&
                      search?.search?.fillOnly == false &&
                      DirectOpen.match("打开Edge浏览器，进入百度，在搜索框里输入测试并回车",apps:installed)?.search?.fillOnly == false,
                      "fill never implies submit, explicit Return requests results")
            let literal = DirectOpen.match("打开 Edge 浏览器，然后访问 baidu.com. 在搜索框内输入测试，不要提交。",apps:installed)
            let submitted = DirectOpen.match("用 Edge 帮我在 YouTube 的网页上搜索框输入测试，然后按下回车。",apps:installed)
            try check(literal?.search?.fillOnly == true && literal?.search?.term == "测试" &&
                      submitted?.search?.fillOnly == false && submitted?.search?.term == "测试",
                      "natural browser phrases distinguish explicit submission from a fill-only instruction")
            let unclear = Session()
            unclear.live = true
            unclear.draft = "打开 Edge，访问一个网站帮我搜一下"
            unclear.start(entry:.typed)
            try check(unclear.phase == .needsInput && unclear.review == nil && unclear.calls == 0 &&
                      !unclear.draft.isEmpty && unclear.steps == 0, "an ambiguous browser request keeps the draft without opening or inspecting a stale tab")
            try check(DirectOpen.match("进入 Edge，进入 YouTube",apps:installed)?.page?.host == "www.youtube.com" &&
                      DirectOpen.match("用edge浏览器在油管搜一下「IShowSpeed」",apps:installed)?.search?.term == "IShowSpeed" &&
                      DirectOpen.match("打开edge，进入example.org",apps:installed)?.page?.host == "example.org" &&
                      DirectOpen.match("Open Edge and visit YouTube and search for cats",apps:installed)?.search?.term == "cats",
                      "chained browser and website requests preserve site and query")
            let escaped = DirectOpen.match("请用 Edge 在谷歌搜索 C++ &q=two#test",apps:installed)?.search
            try check(escaped?.url.absoluteString == "https://www.google.com/search?q=C%2B%2B%20%26q%3Dtwo%23test" &&
                      escaped?.matches(escaped!.url) == true && DirectOpen.pageURL(escaped!.url.absoluteString) == nil,
                      "literal search terms cannot inject parameters, raw search URLs stay blocked")
            let wrong = ["https://www.baidu.com.evil.org/","https://www.baidu.com/s","https://www.baidu.com/?action=send",
                         "http://www.baidu.com/","https://user@www.baidu.com/","https://www.baidu.com:8080/"]
            try check(wrong.allSatisfy { fill?.search?.matches(URL(string:$0)!) == false } &&
                      search?.search?.matches(URL(string:search!.page!.absoluteString+"&search_query=other")!) == false,
                      "wrong site, changed page and duplicate query cannot pass verification")
            let unsafeSearch = ["不要用edge访问百度搜索测试","打开edge，访问baidu.com.evil.org，搜索框输入测试",
                                "进入Edge，在YouTube搜索测试，然后发消息","用 Edge 在 Google 搜索密码",
                                "用 Edge 在 YouTube 搜索测试并打开第一个视频","用edge打开百度搜索框","打开edge，访问http://baidu.com，搜索测试"]
            try check(unsafeSearch.allSatisfy { DirectOpen.match($0,apps:installed) == nil } &&
                      DirectOpen.match("搜索测试",apps:installed) == nil &&
                      DirectOpen.match("搜索测试",apps:installed,browser:edge,currentSite:.youtube)?.search?.site == .youtube,
                      "no search on negation, missing context, unsafe host, secret or compound action")
            open.draft = "打开edge浏览器，访问baidu.com。搜索框输入测试"
            if Access.granted {
                open.start()
                try await wait(open,.reviewing)
                try check(open.calls == 0 && open.steps == 0 && open.directOpen?.search?.fillOnly == true,
                          "workspace still previews the search and does not dispatch")
                open.stop(rejected:true)
            }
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
                  ScreenCommand.read("请在当前页面向上滑动") == .scroll(.scrollUp) &&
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
        try check(ScreenCommand.read("打开画笔") == .pen && ScreenCommand.read("撤销一笔") == .undoInk &&
                  ScreenCommand.read("Finish drawing") == .finishInk && ScreenCommand.read("不要打开画笔") == nil,
                  "only explicit local pen commands")
        guard let safari = installed.first(where:{ $0.id == "com.apple.Safari" }) else {
            throw CheckFailure(message:"Safari missing from system choices")
        }
        let channel = DirectOpen.match("Open YouTube channel @Trial_Case in Safari",apps:installed)
        if let edge = installed.first(where: { $0.id == "com.microsoft.edgemac" }) {
            let request = "在 YouTube 搜索 IShowSpeed 用 Edge"
            let chosen = DirectOpen.match(request,apps:installed,browser:safari)
            try check(chosen?.app == edge && chosen?.search?.term == "IShowSpeed" &&
                      DirectOpen.match(request,apps:[safari],browser:safari) == nil,
                      "trailing browser preference overrides the last browser and never leaks into the query")
        }
        let gated = Session()
        gated.live = true
        gated.draft = "Open https://example.org/delete in Safari"
        gated.start(entry:.spoken)
        try await wait(gated,.reviewing)
        gated.switchWorkspace(live:false,web:false)
        try check(gated.live && gated.phase == .reviewing,"mode switching cannot bypass review")
        try check(gated.steps == 0 && gated.directOpen?.handsFree == false,"speech does not auto-open arbitrary site actions")
        gated.stop()
        gated.draft = "Open https://example.org/delete in Safari"
        gated.start(entry:.typed)
        try await wait(gated,.reviewing)
        try check(gated.review?.risk == .consequential && gated.steps == 0,"Return cannot dispatch an arbitrary URL path")
        gated.stop()
        let remote = Session(desktop:SimulatedWindow())
        remote.live = true
        remote.foreground = Target(id:123,name:"Test",launched:nil)
        remote.draft = "Read this window"
        remote.start(entry:.typed)
        try await wait(remote,.sharing)
        try check(remote.calls == 0 && !remote.automatic, "Return never implicitly shares a window with a remote provider")
        remote.stop()
        if LocalModel.available {
            let window = SimulatedWindow(), model = ModelStub()
            let local = Session(delay:1_000_000,desktop:window,plan:model.next)
            local.live = true
            local.provider.local = true
            local.foreground = remote.foreground
            local.draft = "Press Increment in this window"
            local.start(entry:.typed)
            try await wait(local,.reviewing)
            let applied = await window.applied
            try check(local.calls == 1 && local.automatic && local.review?.proposal.operation == .press &&
                      applied == 0, "typed current-window request plans locally without clicking, then waits before press")
            local.stop()
            await window.truncate()
            local.draft = "Press Increment in this window"
            local.start(entry:.typed)
            try await wait(local,.reviewing)
            let appliedAfter = await window.applied
            try check(local.calls == 1 && !local.automatic && appliedAfter == 0,
                      "partial local observation permits one plan, never auto-dispatch")
            local.stop()
        }
        let crowded = (0..<80).map { Control(id:$0,role:"AXButton",label:$0 == 79 ? "FindMe" : "Other",value:"",press:true,replace:false) }
        let kept = LocalModel.fittingRows(Array(repeating:String(repeating:"值",count:40),count:80),controls:crowded,request:"Press FindMe",budget:500)
        try check(kept == [0,1,2,79],"large planner views retain the requested control within the UTF-8 budget")
        try check(LocalModel.asksForValue("What is the value of ResearchTitle?") &&
                  LocalModel.asksForValue("当前窗口显示了什么？") && !LocalModel.asksForValue("Append Orchid"),
                  "direct window questions offer no write or navigation action")
        if CommandLine.arguments.contains("--local-model") {
            let controls = (1...80).map { id in
                Control(id:id,role:id == 80 ? "AXTextField" : "AXStaticText",
                        label:id == 80 ? "ResearchTitle" : "Column \(id)",
                        value:id == 80 ? "Orchid" : String(repeating:"tab group example ",count:7),
                        press:false,replace:id == 80,path:String(repeating:"/AXGroup[1]",count:9))
            }
            let view = SceneState(app:"Test",window:"Large window",controls:controls,truncated:true)
            let reply = try await LocalModel.next(PlannerAPI.Input(
                request:"What is the exact visible value of ResearchTitle?",scene:view,history:[]))
            try check(reply.summary.contains("Orchid") && reply.operation == .completed && reply.target == nil,
                      "real Apple model reads item 80 in a partial view without proposing edits")
        }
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
        let finished = response.replacingOccurrences(of: "\"message\"",with:"\"finish_reason\":\"stop\",\"message\"")
        let complete = try PlannerAPI.decode(Data(finished.utf8))
        try check(complete.target == 2,"complete stop decision accepted")
        for invalid in [finished.replacingOccurrences(of:"\"stop\"",with:"null"),
                        finished.replacingOccurrences(of:"\"stop\"",with:"\"length\""),
                        finished.replacingOccurrences(of:"]}",with:",{}]}")] {
            try check(rejects { _ = try PlannerAPI.decode(Data(invalid.utf8)) }, "incomplete or multiple Chat choices blocked")
        }
        let chat = Provider(endpoint:"https://api.openai.com/v1/chat/completions",model:"example",key:"synthetic-test")
        let official = try PlannerAPI.request(for:input,provider:chat)
        let chatBody = try JSONSerialization.jsonObject(with:official.httpBody!) as? [String:Any]
        try check((chatBody?["store"] as? Bool) == false && !body.contains("\"store\""), "storage flag only for official Chat endpoint")
        try check(rejects { _ = try PlannerAPI.decode(Data(response.replacingOccurrences(of: "press", with: "shell").utf8)) },
                  "unknown operation blocked")
        try check(rejects { _ = try PlannerAPI.decode(Data("bad".utf8)) }, "malformed provider reply blocked")
        let responsesProvider = Provider(endpoint:Provider.responsesEndpoint,model:Provider.responsesModel,key:"synthetic-test")
        let customAPI=Provider(endpoint:"https://gateway.example.org/v1/chat/completions",model:"custom-model",
                               key:"example-only",allowPublicWeb:true,edgeSites:"https://example.org",edgePictures:true)
        let restoredAPI=try SavedAPI.decode(SavedAPI.encode(customAPI))
        try check(restoredAPI.endpoint==customAPI.endpoint && restoredAPI.key==customAPI.key &&
                  restoredAPI.model==customAPI.model && !restoredAPI.local && restoredAPI.trustedEdgeSites.isEmpty &&
                  !restoredAPI.edgePictures && !restoredAPI.allowPublicWeb,"custom API restores endpoint and key without picture or site grants")
        try check(rejects { _ = try SavedAPI.encode(Provider(endpoint:"http://example.org/api",key:"example-only")) } &&
                  rejects { _ = try SavedAPI.decode(Data("bad".utf8)) } &&
                  rejects { _ = try SavedAPI.encode(Provider()) },"reject corrupt, insecure or keyless saved configuration")
        let native = try PlannerAPI.request(for:input,provider:responsesProvider)
        let packetJSON = try JSONSerialization.jsonObject(with:native.httpBody!) as! [String:Any]
        try check(!responsesProvider.allowPublicWeb && packetJSON["store"] as? Bool == false &&
                  packetJSON["input"] != nil && packetJSON["messages"] == nil &&
                  !String(decoding:native.httpBody!,as:UTF8.self).contains("synthetic-test"),
                  "Responses request uses the header only and sharing defaults off")
        let encoded = #"{"status":"completed","output":[{"type":"reasoning"},{"type":"message","role":"assistant","content":[{"type":"output_text","text":"{\"operation\":\"press\",\"target\":1,\"evidence\":[4],\"summary\":\"Next\"}"}]}]}"#
        let decision = try PlannerAPI.decode(Data(encoded.utf8),responses:true)
        try check(decision.operation == .press && decision.evidence == [4],"Responses output and references decoded")
        for (original,bad) in [("completed","incomplete"),("reasoning","tool_call"),("reasoning","message"),("output_text","refusal")] {
            try check(rejects { _ = try PlannerAPI.decode(Data(encoded.replacingOccurrences(of:original,with:bad).utf8),responses:true) },
                      "no dispatch on Responses \(bad)")
        }
        let site = "https://example.org/library/"
        try check(EdgeKind.current("在 Edge 当前标签页中读取价格") && EdgeKind.current("Sort this table by region") &&
                  EdgeKind.current("把表格按总额排序") && !EdgeKind.current("用 Edge 打开 YouTube 搜索框") &&
                  EdgeKind.address("Use Edge to open \(site) and find the title")?.absoluteString==site &&
                  !EdgeKind.current("打开计算器") && EdgeKind.address("用 Edge 打开 \(site) 找出第一篇文章")?.absoluteString==site,
                  "current tab and explicit Edge address route without an isolated browser")
        try check(EdgeKind.current("圈出图表最高点") && !EdgeKind.current("屏幕便签 记得看图表") &&
                  EdgeKind.embedded("查看这个 iframe") && EdgeKind.embedded("嵌入式网页") &&
                  !EdgeKind.embedded("read the main page") && !EdgeKind.visual("read the table"),
                  "explicit canvas and embedded-page routing preserves local notes")
        try check(EdgeTab.matchingHosts(["test.com","sub.test.com"],request:"看 SUB.test.com 的 iframe") == [1] &&
                  EdgeTab.matchingHosts(["test.com"],request:"read wrong.test.com iframe").isEmpty &&
                  EdgeTab.matchingHosts(["a.test","a.test"],request:"a.test iframe").count==2,
                  "frame host is exact and duplicate candidates remain ambiguous")
        let grants = Provider(edgeSites:"https://example.org/, http://no.test https://x.test:99 https://user@site.test https://deny.test/path https://q.test/?p=1")
        try check(grants.trustedEdgeSites == ["https://example.org"],"only exact HTTPS origins qualify")
        func allowsEdge(_ kind:EdgeKind,_ label:String,_ query:String?=nil,_ value:String="") throws -> Bool {
            let widget=Control(id:7,role:"Edge widget",label:label,value:value,press:query==nil,replace:query != nil,edge:kind)
            let root=SceneState(app:"Microsoft Edge",window:"https://example.org",controls:[widget],truncated:false)
            let p=Proposal(operation:query==nil ? .press : .replace,target:7,text:query,summary:"Do it")
            let risk=try Policy.check(p,widget,in:root)
            return EdgeKind.permits(Review(risk:risk,proposal:p,item:widget,scene:root),request:"Filter by North")
        }
        try check(try allowsEdge(.sort,"Sort names") && allowsEdge(.search,"Search","North") &&
                  !allowsEdge(.search,"Search","South") && !allowsEdge(.search,"Search","North","Old") &&
                  !allowsEdge(.other,"Looks safe") && !allowsEdge(.tab,"Delete record") && !allowsEdge(.link,"Sign out"),
                  "Edge restricts automatic actions to browsing and literal empty-field queries")
        let widget=Control(id:7,role:"Edge tab",label:"News",value:"",press:true,replace:false,edge:.tab)
        let decodedWidget=try JSONDecoder().decode(Control.self,from:JSONEncoder().encode(widget))
        try check(decodedWidget.edge==nil,"a serialized row cannot authorize an Edge action")
        try check(PublicWebTask.start("在 \(site) 比较两篇文章")?.absoluteString == site &&
                  PublicWebTask.start("https://example.org read the first story")?.absoluteString == "https://example.org/" &&
                  PublicWebTask.start("Open \(site) and find a diagram")?.absoluteString == site,
                  "a new address and unfamiliar request can start scoped research")
        try check(["Don't visit \(site) or read it","Use Edge to open \(site) and find the title",
                   site, "Open \(site) then go to https://other.org/", "请不要打开 \(site) 读取内容",site+" 请勿访问"].allSatisfy {
            PublicWebTask.start($0) == nil
        },"research does not override a browser, a negation or multiple destinations")
        try check(["https://app.local/","https://127.0.0.1/","https://site.com:8080/","https://user@example.org/",
                   site+"?foo=bar",site+"checkout/",site+"log-out",site+"logout",site+"reset",site+"download.zip",
                   site+"%2faccount",site+"../read",site+"admin/edit"].allSatisfy { PublicWebTask.destination($0) == nil },
                  "reject private, ambiguous, transactional and download addresses")
        let link = Control(id:1,role:"Web link",label:"Index",value:"/library/",press:true,replace:false,browsing:true)
        let facts = SceneState(app:"OpenSkyDive Web",window:site,controls:[link],truncated:false)
        let remoteCopy = try JSONDecoder().decode(Control.self,from:JSONEncoder().encode(link))
        var research = Runtime()
        let follow = try research.review(decision,item:link,scene:facts,live:true)
        let ordinary = try research.review(decision,item:remoteCopy,scene:facts,live:true)
        try check(!remoteCopy.browsing && Policy.automatic(follow,web:true) && !Policy.automatic(ordinary,web:true),
                  "only native research links qualify for automatic navigation")
        research.remember([1,1,999],from:facts)
        let carried = research.input(request:"Compare",snapshot:facts,plan:nil,visual:nil,omitted:[])
        try check(carried.savedEvidence?.count == 1 && carried.savedEvidence?.first?.contains("Index") == true,
                  "only literal existing public rows are retained once")
        let rows=(1...9).map{Control(id:$0,role:"Edge text",label:"Row \($0)",value:"",press:false,replace:false,edge:.text)}
        var ledger=Runtime()
        ledger.remember(Array(1...7),from:SceneState(app:"Edge",window:"one",controls:rows,truncated:false))
        ledger.remember([8,9],from:SceneState(app:"Edge",window:"two",controls:rows,truncated:false))
        let remembered=ledger.input(request:"Compare",snapshot:facts,plan:nil,visual:nil,omitted:[]).savedEvidence
        try check(remembered?.count==9 && remembered?[6].contains("Row 7")==true,"multi-page comparisons keep every requested row beyond four")
        research.record(follow)
        try check(research.reconcile(facts,request:"Compare")?.verified == false,"link requires a matching navigation receipt")
        let article = URL(string:site+"author")!
        try check(PublicWebTask.canonical(article,location:"http://example.org/library/author/")?.absoluteString ==
                  site+"author/" && ["/library/other/","https://other.org/library/author/","/library/author/?x=1"].allSatisfy {
                    PublicWebTask.canonical(article,location:$0) == nil
                  },"canonical URLs may only add a trailing slash and always keep HTTPS")
        try check(PublicWebTask.destination(site+"research-update/") != nil &&
                  PublicWebTask.destination(site+"update/100") == nil,"article titles distinguished from update routes")
        try check(rejects { try Provider(endpoint:Provider.responsesEndpoint,model:"example").validate() },
                  "missing Responses key detected before networking")
        let configFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:configFile) }
        let fakeKey = "sk-" + String(repeating:"x",count:19)
        try "OPENAI_API_KEY=\"\(fakeKey)\"\nOPENAI_MODEL=gpt-test\nOPENAI_BASE_URL=https://other.org".write(to:configFile,atomically:true,encoding:.utf8)
        let imported = try Provider.openAIConfiguration(from:configFile)
        try check(imported.endpoint == Provider.responsesEndpoint && imported.model == "gpt-test" &&
                  imported.key == fakeKey && !imported.allowPublicWeb,"explicit import cannot set a custom host or auto-sharing")
        try "OPENAI_API_KEY=$(echo abc)\nOPENAI_MODEL=gpt-test".write(to:configFile,atomically:true,encoding:.utf8)
        try check(rejects { _ = try Provider.openAIConfiguration(from:configFile) },"configuration never expands shell syntax")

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
        var rotating = Runtime()
        func rotatingView(_ n: Int) -> SceneState {
            let entry = Control(id:n,role:"AXButton",label:n % 2 == 0 ? "Menu" : "Details",value:"",press:true,replace:false)
            return SceneState(app:"Lab",window:"Clock",controls:[entry],truncated:false)
        }
        for n in 1...4 {
            let view = rotatingView(n)
            let step = try rotating.review(Proposal(operation:.press,target:n,summary:"read"),item:view.controls[0],scene:view,live:true)
            rotating.record(step)
            _ = rotating.reconcile(rotatingView(n+1),request:"Read")
        }
        let fresh = rotatingView(5)
        try check(rejects { _ = try rotating.review(Proposal(operation:.press,target:5,summary:"retry"),item:fresh.controls[0],scene:fresh,live:true) },
                  "unverified A-B cycle cannot be replayed through rotating ids")
        let another = SceneState(app:fresh.app,window:"Different",controls:fresh.controls,truncated:false)
        _ = try rotating.review(Proposal(operation:.press,target:5,summary:"read"),item:fresh.controls[0],scene:another,live:true)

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
        let line=Proposal(operation:.completed,summary:"Result",ink:[0,0,500,500,1000,1000],color:"red")
        let (stroke,pen)=try line.stroke(in:windowImage,request:"用红线圈出最高柱")
        try check(stroke==[CGPoint(x:100,y:100),CGPoint(x:500,y:400),CGPoint(x:900,y:700)] && pen==0,
                  "annotation maps to the chart crop")
        try check(rejects{ _=try line.stroke(in:windowImage,request:"read value") } &&
                  [[1,2],[1,2,3,4,5],[0,0,1,1001],Array(repeating:1,count:362)].allSatisfy{ raw in
                    rejects{ _=try Proposal(operation:.completed,summary:"Result",ink:raw).stroke(in:windowImage,request:"draw") }
                  },"no unsolicited, malformed or oversized drawings")
        let hover=Proposal(operation:.hover,summary:"Tooltip",points:[250,25])
        let chart=SceneState(app:"Edge",window:"example",controls:[
            Control(id:1,role:"Edge canvas",label:"Chart",value:"",press:false,replace:false,edge:.canvas)],truncated:false)
        let point=try hover.validate(in:chart,image:windowImage)!
        let tip=Review(risk:try Policy.check(hover,point,in:chart),proposal:hover,item:point,scene:chart)
        try check(EdgeKind.permits(tip,request:"悬停") && !EdgeKind.permits(tip,request:"read the chart") &&
                  !EdgeKind.permits(tip,request:"不要悬停，只看图表") && !EdgeKind.permits(tip,request:"Don't hover") &&
                  rejects{ _=try line.stroke(in:windowImage,request:"不用画线") } &&
                  rejects{ _=try hover.validate(in:scene,image:windowImage) } &&
                  rejects{ _=try line.validate(in:scene,image:windowImage) },"auto-hover requires a canvas and explicit intent")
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
            LocalModel.requestedPress(.init(request:request,scene:SceneState(app:"OpenSkyDive Web",window:"Web",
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
                try check(context.history.count == 9 && context.history[0].result.contains("8 earlier") && context.history[0].result.contains("expand ×8") &&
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
