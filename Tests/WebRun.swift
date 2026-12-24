import WebKit

@main enum WebRun {
    @MainActor static func checkSelection(_ desk:WebDesk) async throws {
        for variant in ["matching","anonymous","renamed","ambiguous","different options"] {
            let id = variant=="anonymous" ? "" : "id=region"
            desk.view.loadHTMLString("""
                <label>Region<select \(id) aria-labelledby="label">
                <option>West</option><option>East</option></select></label>
                <script>
                const original=document.querySelector('select')
                original.onchange = () => {
                    const next=original.cloneNode(true);
                    next.value=original.value;
                    if (\(variant=="renamed"))next.id="unrelated";
                    if (\(variant=="different options"))next.options[0].value="other";
                    original.replaceWith(next);
                    if (\(variant=="ambiguous")) document.body.appendChild(next.parentElement.cloneNode(true));
                }
                </script>
                """,baseURL:nil)
            try await Task.sleep(for:.milliseconds(400))
            let before = try await desk.observe()
            guard let item = before.controls.first(where:{$0.role=="Web select"}) else { throw Problem("Missing selector") }
            let proposal = Proposal(operation:.choose,target:item.id,text:"East",summary:"Choose East")
            let review = try Runtime().review(proposal,item:item,scene:before,live:true)
            try await desk.apply(review)
            let after = try await desk.observe()
            let observed = desk.hasRebuiltSelection(review,in:after)
            guard !ResultCheck.verified(review,after:after), observed == (variant=="matching"),
                  !desk.hasRebuiltSelection(review,in:after) else { throw Problem("Bad selection evidence: "+variant) }
            do { try await desk.apply(review); throw Problem("Reused approval") }
            catch let e as Problem where e.message.contains("Expired") {}
            print("PASS rebuilt select",variant,"proof",observed,"no approval reuse")
        }
    }

    @MainActor static func main() async {
        NSApplication.shared.setActivationPolicy(.accessory)
        let s = Session()
        s.live = true
        s.webMode = true
        s.provider.local = true
        do {
            try s.browser.open("")
            try await Task.sleep(for:.seconds(1))
            s.draft = "Expand Catalog, then expand Filters. Choose West in Region. Then press Show stock."
            s.start()
            var shared = false, approvals = 0
            let deadline = Date().addingTimeInterval(120)
            while s.phase.active && Date() < deadline {
                if s.phase == .sharing && !shared {
                    print("Start",s.scene?.controls.map { $0.label } ?? [])
                    s.share(s.shareID,continuous:true)
                    shared = true
                } else if s.phase == .reviewing, let review = s.review {
                    let p = review.proposal
                    print("Review",s.steps,p)
                    guard review.risk == .consequential,
                          (s.steps == 2 && p.operation == .choose && p.text == "West") ||
                          (s.steps == 3 && p.operation == .press && review.item.label == "Show stock")
                    else { throw Problem("Unexpected proposal") }
                    s.approve(review.id)
                    guard s.phase == .reviewing else { throw Problem("Missing confirmation") }
                    s.approve(review.id,confirmed:true)
                    approvals += 1
                } else if s.phase == .sharing { break }
                try await Task.sleep(for:.milliseconds(140))
            }
            let result = try await s.browser.view.evaluateJavaScript("document.querySelector('output')?.textContent") as? String
            guard result == "West stock: 42", approvals == 2, s.steps == 4,
                  s.events.filter({ $0.title.hasPrefix("Auto ·") }).count == 2 else { throw Problem("Unverified web run") }
            print("PASS local model, 2 automatic expansions, two gated actions, independent DOM",result!)
            s.stop()
            let scene = try await s.browser.observe()
            guard let button = scene.controls.first(where:{ $0.label == "Show stock" }) else { throw Problem("Missing button") }
            let plan = Proposal(operation:.press,target:button.id,summary:"test")
            let check = try Runtime().review(plan,item:button,scene:scene,live:true)
            _ = try await s.browser.view.evaluateJavaScript("const btn=document.querySelector('button');btn.replaceWith(btn.cloneNode(true));true")
            do { try await s.browser.apply(check); throw Problem("Stale node accepted") }
            catch let e as Problem where e.message.contains("changed") { print("PASS identical-looking DOM replacement rejected") }
            let scope = s.browser.scope
            let url = try await s.browser.view.evaluateJavaScript("history.replaceState(null,'','#changed');location.href") as? String
            guard url?.hasSuffix("#changed") == true else { throw Problem("URL mutation did not occur") }
            try await Task.sleep(for:.milliseconds(200))
            _ = try await s.browser.observe()
            guard scope != s.browser.scope else { throw Problem("Web permission survived an address change") }
            print("PASS same-document URL change invalidates continuous scope")
            // The offline sample only allows navigation to exactly about:blank.
            // Load a second document at that same URL and prove it really replaced the first.
            _ = try await s.browser.view.evaluateJavaScript("history.replaceState(null,'','about:blank');window.previousSample=true;true")
            _ = try await s.browser.observe()
            let updated = s.browser.scope
            s.browser.view.loadHTMLString(WebDesk.sample,baseURL:nil)
            try await Task.sleep(for:.seconds(1))
            _ = try await s.browser.observe()
            guard try await s.browser.view.evaluateJavaScript("!window.previousSample && location.href==='about:blank'") as? Bool == true
                else { throw Problem("New document did not load") }
            guard updated != s.browser.scope else { throw Problem("Web permission survived reload") }
            print("PASS new document invalidates continuous scope")
            s.extended = true
            s.draft = "Expand Catalog."
            s.start()
            while s.phase == .observing { try await Task.sleep(for:.milliseconds(100)) }
            let oldPreview = s.shareID
            s.browser.view.loadHTMLString(WebDesk.sample,baseURL:nil)
            try await Task.sleep(for:.seconds(1))
            s.share(oldPreview,continuous:true)
            guard s.phase == .paused, s.calls == 0 else { throw Problem("Stale preview granted access") }
            print("PASS navigation invalidates pending preview")
            _ = try await s.browser.view.evaluateJavaScript("document.querySelector('details').ontoggle=()=>document.body.setAttribute('aria-busy','true');true")
            s.resume()
            while s.phase == .observing { try await Task.sleep(for:.milliseconds(100)) }
            let start = Date()
            s.share(s.shareID,continuous:true)
            while s.phase.active && s.phase != .paused && Date().timeIntervalSince(start)<85 {
                try await Task.sleep(for:.milliseconds(200))
            }
            guard Date().timeIntervalSince(start)>=45, s.steps == 1, s.calls == 1, !s.automatic, s.phase == .paused,
                  s.question.contains("busy") else { throw Problem("Stalled task failed to pause") }
            _ = try await s.browser.view.evaluateJavaScript("document.body.removeAttribute('aria-busy');true")
            s.resume()
            while s.phase == .observing { try await Task.sleep(for:.milliseconds(100)) }
            guard s.phase == .sharing, !s.automatic, s.steps == 1, s.calls == 1,
                  s.scene?.controls.contains(where:{ $0.label == "Catalog" && $0.value == "Open" }) == true
                  else { throw Problem("Resume lost progress or replayed an action") }
            print("PASS 45s timeout, resume preserved progress, fresh preview, no action replay")
            s.stop()
            try await checkSelection(s.browser)
            s.browser.view.loadHTMLString("""
                <main><p>Report is ready</p><ul><li>Twenty units</li></ul>
                <p><span contenteditable>Unsent draft</span></p>
                <nav><p>Link menu</p></nav><form><p>Form instructions</p></form>
                <p><span aria-hidden=true>Hidden note</span></p></main>
                """,baseURL:nil)
            try await Task.sleep(for:.milliseconds(400))
            let report = try await s.browser.observe()
            let text = Set(report.controls.map { $0.label })
            guard text.contains("Report is ready"), text.contains("Twenty units"),
                  text.isDisjoint(with:["Unsent draft","Link menu","Form instructions","Hidden note"])
              else { throw Problem("Unexpected article text") }
            print("PASS article text excludes navigation, forms, editable and hidden content")
        } catch {
            print("FAIL",error)
            for e in s.events { print(e.title,e.detail) }
            exit(1)
        }
    }
}
