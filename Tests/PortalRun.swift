import WebKit

@main enum PortalRun {
    @MainActor static func main() async {
        NSApplication.shared.setActivationPolicy(.accessory)
        let s = Session()
        s.live = true
        s.webMode = true
        s.provider.local = true
        let browser = s.browser
        do {
            let sites = try String(contentsOfFile:CommandLine.arguments[1],encoding:.utf8).components(separatedBy:"\n")
            let home = sites[0], auth = sites[1], frame = sites[2]
            func waitFor(_ label:String,_ condition:()->Bool) async throws {
                for _ in 0..<120 where !condition() { try await Task.sleep(for:.milliseconds(100)) }
                if !condition() { throw Problem("Timed out: "+label) }
            }
            do { try browser.open(home,login:auth,frames:auth); throw Problem("Conflicting origins") }
            catch let e as Problem where e.message.contains("Keep identity") { print("PASS identity providers cannot be selected as frames") }
            try browser.open(home,login:auth,frames:frame)
            try await waitFor("landing") { browser.ready }
            s.draft = "Expand Inventory and select North in Region."
            s.start()
            try await waitFor("private takeover") { s.phase == .paused && browser.manual }
            guard s.calls == 0, s.scene == nil, s.review == nil else { throw Problem("Login reached planner") }
            print("PASS login controls suspend before first call")
            // Stand in only for a user's interaction with the disposable, account-free test sign-in.
            _ = try await browser.view.evaluateJavaScript("document.querySelector('a').click();true")
            try await waitFor("identity") { browser.currentSite == auth && browser.ready }
            do { try browser.endSignIn(); throw Problem("Premature exit") }
            catch let e as Problem where e.message.contains("Return") {}
            _ = try await browser.view.evaluateJavaScript("document.querySelector('#demo').click();true")
            try await waitFor("callback and frame") { browser.currentSite == home && browser.ready && !browser.surfaces.isEmpty }
            try browser.endSignIn()
            guard let surface = browser.surfaces.first, surface.origin == frame else { throw Problem("Wrong frame") }
            let first = try await browser.observe()
            guard first.controls.contains(where:{ $0.label=="Welcome Demo" }),
                  !first.controls.contains(where:{ $0.label=="Inventory" }) else { throw Problem("Scope leakage") }
            print("PASS private redirect, separate identity provider, return to signed-in portal")
            try browser.select(surface.id)
            _ = try await browser.view.evaluateJavaScript("document.querySelector('iframe').hidden=true;true")
            do { _ = try await browser.observe(); throw Problem("Observed hidden frame") }
            catch let e as Problem where e.message.contains("visible") { print("PASS hidden frame blocked") }
            _ = try await browser.view.evaluateJavaScript("document.querySelector('iframe').hidden=false;true")
            s.resume()
            try await waitFor("frame controls") { s.phase == .sharing }
            guard s.scene?.window.contains(frame) == true, s.scene?.controls.contains(where:{ $0.label=="Inventory" }) == true else { throw Problem("Wrong embedded document") }
            s.share(s.shareID,continuous:true)
            let deadline = Date().addingTimeInterval(100)
            while s.phase.active && Date()<deadline {
                if let r = s.review {
                    print("Model",r.proposal)
                    guard r.proposal.operation == .choose, r.proposal.text == "North", r.item.label == "Region", r.risk == .consequential, s.steps == 1 else { throw Problem("Unexpected action") }
                    let outline = try await browser.outline(r)
                    guard let screen = NSScreen.screens.first, let window = browser.view.window else { throw Problem("Missing display") }
                    let content = window.convertToScreen(browser.view.convert(browser.view.bounds,to:nil))
                    let point = CGPoint(x:outline.midX-content.minX,y:outline.midY-(screen.frame.maxY-content.maxY))
                    let inside = try await browser.view.callAsyncJavaScript("return document.elementFromPoint(x,y)===document.querySelector('iframe')",
                        arguments:["x":point.x,"y":point.y],in:nil,contentWorld:.page)
                    guard inside as? Bool == true, s.steps==1, s.review?.id == r.id else { throw Problem("Incorrect frame outline") }
                    print("PASS current iframe outline in parent, no dispatch")
                    s.approve(r.id,confirmed:true)
                }
                if s.steps==2 && s.phase != .applying && s.phase != .observing { break }
                try await Task.sleep(for:.milliseconds(100))
            }
            let value = try await browser.view.evaluateJavaScript("document.querySelector('output').textContent") as? String
            guard value=="North stock 81", s.steps==2 else { throw Problem("Missing independent parent receipt") }
            print("PASS Apple model auto expand, gated select, cross-origin iframe and parent report",value!)
            s.stop()
            let scene = try await browser.observe()
            let select = scene.controls.first(where:{ $0.label == "Region" })!
            let old = try Runtime().review(Proposal(operation:.choose,target:select.id,text:"South",summary:"Stale test"),item:select,scene:scene,live:true)
            _ = try await browser.view.evaluateJavaScript("const f=document.querySelector('iframe');f.src=f.src;true")
            try await waitFor("frame reload") { browser.surfaces.first?.id != surface.id && !browser.surfaces.isEmpty }
            do { _ = try await browser.outline(old); throw Problem("Old highlight accepted") }
            catch let p as Problem where p.message.contains("frame") || p.message.contains("Expired") {}
            do { try await browser.apply(old); throw Problem("Old approval accepted") }
            catch let p as Problem where p.message.contains("frame") || p.message.contains("Expired") {}
            print("PASS replacement iframe invalidates approval")
            try browser.select(nil)
            _ = try await browser.view.evaluateJavaScript("document.body.appendChild(document.createElement('div')).attachShadow({mode:'open'}).innerHTML='<input type=password>';true")
            do { _ = try await browser.observe(); throw Problem("Observed password form") }
            catch is SignInRequired { print("PASS shadow password form blocks observation") }
            let prior = browser.scope
            browser.view.load(URLRequest(url:URL(string:home+"/slow")!))
            try await waitFor("slow page started") { browser.view.isLoading }
            let delayed = try await browser.observe()
            guard prior != browser.scope, delayed.controls.contains(where:{$0.label=="Updated report"}) else {
                throw Problem("Stale document after slow navigation")
            }
            print("PASS slow page navigation waited for fresh document and reset scope")
            browser.clear()
            try browser.open(home)
            try await waitFor("fresh") { browser.ready }
            do { _ = try await browser.observe(); throw Problem("Retained account") }
            catch is SignInRequired { print("PASS fresh browser is signed out") }
            browser.view.window?.orderOut(nil)
            do { _ = try await browser.observe(); throw Problem("Hidden workspace was observed") }
            catch let p as Problem where p.message.contains("closed") { print("PASS closed window does not trigger sign-in") }
        } catch {
            print("FAIL",error,s.phase,browser.blocked,browser.currentSite,browser.surfaces.count)
            for e in s.events.suffix(8) { print(e.title,e.detail) }
            exit(1)
        }
    }
}
