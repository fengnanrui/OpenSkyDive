import WebKit

/// Integration only. Use the operators' published trial identities in isolated
/// windows. The application and the model never perform these sign-in steps.
@main @MainActor enum PublicDemo {
    static func wait(_ label:String, until test:() async throws -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by:.seconds(32))
        while ContinuousClock.now < end {
            if try await test() { return }
            try await Task.sleep(for:.milliseconds(250))
        }
        throw Problem("Timeout waiting for " + label)
    }

    static func signIn(_ s:Session, books:Bool) async throws {
        let desk = s.browser
        let origin = books ? "https://demo.bookstackapp.com" : "https://www.saucedemo.com"
        try desk.open(origin + (books ? "/login" : "/"),privateStart:true)
        try await wait("public demo") { desk.ready && desk.currentSite == origin }
        let web = desk.view!
        do { _ = try await desk.observe(); throw Problem("Login was not isolated") }
        catch is SignInRequired {}
        if books {
            let info = WebDesk()
            defer { info.clear() }
            try info.open("https://www.bookstackapp.com/",privateStart:true)
            try await wait("published demo form") { info.ready && info.currentSite == "https://www.bookstackapp.com" }
            guard let demo = try await info.view.callAsyncJavaScript("""
                if(location.href!=='https://www.bookstackapp.com/')return null;
                const form = document.querySelector('.demo-box');
                return Array.from(form.querySelectorAll('input[readonly]'),e=>e.value)
                """,arguments:[:],in:nil,contentWorld:.defaultClient) as? [String],demo.count==2 else { throw Problem("Demo form changed") }
            let result = try await web.callAsyncJavaScript("""
                if(location.href!=='https://demo.bookstackapp.com/login')return false;
                const form = document.querySelector('#login-form');
                if(!form || form.action!==location.href || form.method!=='post')return false;
                form.elements.email.value=demo[0];
                form.elements.password.value=demo[1];
                form.requestSubmit();
                return true
                """,arguments:["demo":demo],in:nil,contentWorld:.defaultClient)
            guard result as? Bool == true else { throw Problem("Unexpected demo login page") }
        } else {
            try await wait("published store sign-in form") {
                try await web.evaluateJavaScript("!!(document.querySelector('#login-button') && document.querySelector('#login_credentials')?.innerText && document.querySelector('.login_password')?.innerText)") as? Bool == true
            }
            let result = try await web.callAsyncJavaScript("""
                if(location.href!=='https://www.saucedemo.com/')return false;
                const advertised = document.querySelector('#login_credentials')?.innerText.split(/\\s+/);
                const sample = document.querySelector('.login_password')?.innerText.trim().split(/\\s+/).pop();
                const trial = advertised?.filter(name=>/^standard_[a-z]+$/.test(name));
                if(trial?.length!==1 || !sample)return false;
                for (const [id, value] of [['user-name',trial[0]],['password',sample]]) {
                   const el = document.getElementById(id);
                   el.value=value;
                   el.dispatchEvent(new Event('input',{bubbles:true}));
                }
                document.querySelector('#login-button').click();
                return true;
                """,arguments:[:],in:nil,contentWorld:.defaultClient)
            guard result as? Bool == true else { throw Problem("Unexpected store login page") }
        }
        try await wait("signed-in dashboard") {
            guard desk.ready, desk.currentSite==origin, web.url?.path == (books ? "/" : "/inventory.html") else { return false }
            return try await web.evaluateJavaScript(books ? "!!document.querySelector('a[href$=\"/logout\"], form[action$=\"/logout\"], .user-name, .user-avatar')" : "document.querySelectorAll('.inventory_item').length===6") as? Bool == true
        }
        guard desk.manual, s.calls == 0, s.scene==nil else { throw Problem("Private takeover failed") }
        try desk.endSignIn()
        print("PASS",origin,"dedicated public demo login, planner calls",s.calls)
    }

    static func run(_ s:Session, books:Bool) async throws {
        let desk = s.browser
        let web = desk.view!
        let priceSort = "Price (low to high)"
        let name = "Sauce Labs Backpack"
        let menu = "Expand Header Menu"
        let detail = "View details for " + name
        let prompt = books
            ? "Press Expand Header Menu, then press the Books link. On the Books page press Expand Header Menu again, then press the Shelves link. Do nothing else."
            : "Choose Price (low to high) in Sort products. Then reveal and press View details for Sauce Labs Backpack. Tell me its price. Do not add anything to the cart."
        let host = books ? "https://demo.bookstackapp.com" : "https://www.saucedemo.com"
        var verified = 0
        var shares = 0
        s.draft = prompt
        s.start()
        let expiry = ContinuousClock.now.advanced(by:.seconds(140))
        while s.phase.active && ContinuousClock.now < expiry {
            guard desk.currentSite == host, !desk.manual, s.calls <= 10, s.steps <= 9 else { throw Problem("Outside demo scope") }
            if s.phase == .sharing, let scene = s.scene {
                if books && verified == 4 { break }
                guard shares<8, !scene.controls.isEmpty else { throw Problem("Unexpected observation") }
                print("Observed",scene.controls.count,"controls, step",s.steps,"verified",verified)
                if !books && verified==1 && s.steps==1 {
                    guard !s.automatic, scene.controls.contains(where:{$0.label=="Sort products" && $0.value==priceSort}) else {
                        throw Problem("Missing fresh selection or confirmation")
                    }
                    print("PASS new review after rendered select changed")
                }
                shares += 1
                s.share(s.shareID,continuous:!books && verified<2)
            } else if let review = s.review {
                let item = review.item
                let p = review.proposal
                let path = web.url?.path
                if books {
                    switch (verified,path) {
                    case (0,"/"),(2,"/books"):
                        guard p.operation == .press, item.role=="Web button", item.label==menu else { throw Problem("Expected header menu") }
                    case (1,"/"),(3,"/books"):
                        guard p.operation == .press, item.role=="Web link", item.value==(verified==1 ? "/books" : "/shelves") else { throw Problem("Expected library navigation") }
                    default: throw Problem("Unrequested site action")
                    }
                } else if verified==0 {
                    guard p.operation == .choose, item.label=="Sort products",p.text==priceSort else { throw Problem("Expected price sort") }
                } else {
                    guard verified==1,path=="/inventory.html",item.label==detail,
                          p.operation == .press else { throw Problem("Wrong product or action") }
                }
                print("Decision",item.id,p.operation.rawValue,item.label)
                let before = s.steps
                guard review.risk == .consequential else { throw Problem("Action did not require review") }
                s.approve(review.id)
                guard s.phase == .reviewing else { throw Problem("Confirmation missing") }
                s.approve(review.id,confirmed:true)
                try await wait("action receipt") { s.steps==before+1 || !s.phase.active }
                guard s.steps==before+1 else { throw Problem("No dispatch") }
                let check:String
                if books {
                    let next = verified<2 ? "books" : "shelves"
                    check = verified.isMultiple(of:2)
                      ? "!!document.querySelector('header a[href$=\"/\(next)\"]')?.getClientRects().length"
                      : "location.pathname==='/\(next)' && document.querySelector('h1')?.innerText.toLowerCase().includes('\(next)')"
                } else if verified==0 {
                    check = """
                    (()=>{const values=Array.from(document.querySelectorAll('.inventory_item_price'),e=>Number(e.textContent.slice(1)));
                    return values.length===6 && values.every((v,i)=>!i||v>=values[i-1])})()
                    """
                } else {
                    check = "document.querySelector('.inventory_details_name')?.innerText==='Sauce Labs Backpack' && !document.querySelector('.shopping_cart_badge')"
                }
                try await wait("independent page state") {
                    guard desk.ready else { return false }
                    return (try? await web.evaluateJavaScript(check)) as? Bool == true
                }
                verified += 1
                print("Verified",verified)
            } else if s.phase == .paused { break }
            try await Task.sleep(for:.milliseconds(150))
        }
        if books {
            guard verified==4, web.url?.path=="/shelves" else { throw Problem("Library task incomplete") }
            print("PASS authenticated BookStack menu → Books → menu → Shelves, independent heading and URL",s.calls,"model calls")
        } else {
            guard s.events.contains(where:{$0.title.hasPrefix("Auto · Reveal") && $0.title.contains(detail)}) else {
                throw Problem("No scoped automatic reveal")
            }
            guard verified==2, let price=try await web.evaluateJavaScript("document.querySelector('.inventory_details_price').textContent") as? String,
                  price.hasPrefix("$"),s.answer.contains(price.dropFirst()) else { throw Problem("Price readback missing") }
            print("PASS authenticated SauceDemo price sort, auto reveal, product details and matching price",price,s.calls,"model calls")
        }
        s.stop()
    }

    static func main() async {
        NSApplication.shared.setActivationPolicy(.accessory)
        let s = Session()
        s.live = true
        s.webMode = true
        s.provider.local = true
        let books = CommandLine.arguments.contains("books")
        do {
            try await signIn(s,books:books)
            try await run(s,books:books)
            s.browser.clear()
        } catch {
            print("FAIL",(error as? Problem)?.message ?? "WebKit operation failed",s.phase,s.calls,s.steps,s.browser.currentSite)
            print("Proposed",s.review?.proposal.operation.rawValue ?? "none",s.review?.item.role ?? "-",s.review?.item.id ?? 0)
            if s.phase == .failed { print(s.events.last?.detail ?? "") }
            s.stop()
            s.browser.clear()
            exit(1)
        }
    }
}
