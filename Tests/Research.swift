import WebKit

/// Opt-in online checks. The test oracle reads the rendered document separately.
/// It never chooses an action, approves an observation or passes an answer to the model.
@main @MainActor enum Research {
    static let requests = [
        "catalog":"在 https://books.toscrape.com/ 进入 Travel 类别，比较这个类别首页的书价，打开最便宜的那本书。告诉我完整书名、价格和库存数量。",
        "author":"从 https://quotes.toscrape.com/ 进入下一页，打开第二页第一条引用的作者简介，告诉我作者英文原名、出生日期和出生地，保留网页上的英文原文。",
        "compare":"在 https://books.toscrape.com/ 先去 Travel 分类记下第一本书的价格，再进入 Mystery 分类查看第一本书的价格。按这个顺序告诉我两个价格和差价，均保留两位小数。",
        "stories":"Open https://www.python.org/ and go to the Success Stories index. Open its first featured story and report the full title as printed on the story page."
    ]

    static func run(_ name:String, _ s:Session) async throws {
        s.isolatedResearch = true
        if name == "privacy" {
            // No secret, no model and no approval. Load the real site, then
            // check that a preview cannot grant access once it has expired.
            s.live = true
            s.provider = Provider(endpoint:"http://127.0.0.1:1/v1/responses",model:"no-call")
            let workspace = s.browser
            s.draft = requests["catalog"]!
            s.start(entry:.typed)
            let deadline = ContinuousClock.now.advanced(by:.seconds(25))
            while s.phase == .observing && ContinuousClock.now < deadline { try await Task.sleep(for:.milliseconds(100)) }
            guard s.phase == .sharing, s.calls == 0, !s.automatic, s.browser !== workspace,
                  let rows = s.scene?.controls, rows.contains(where:{ $0.press }),
                  rows.allSatisfy({ $0.browsing && !$0.replace && (!$0.press || $0.role == "Web link") }) else {
                throw Problem("Fresh preview or public-only access missing.")
            }
            let expired = s.shareID
            s.pause()
            s.resume()
            while s.phase == .observing && ContinuousClock.now < deadline { try await Task.sleep(for:.milliseconds(100)) }
            guard s.phase == .sharing, s.shareID != expired else { throw Problem("Preview reused.") }
            s.share(expired,continuous:true)
            guard s.phase == .sharing, !s.automatic, s.calls == 0 else { throw Problem("Expired grant accepted.") }
            s.stop()
            guard s.phase == .stopped, s.browser === workspace, s.researchBrowser.view == nil else { throw Problem("Browser not isolated.") }
            print("PASS fresh public window, no implicit model call, stale grant rejected after pause, stop closed public page")
            return
        }
        guard let prompt = requests[name] else { throw Problem("Choose catalog, author, compare or stories.") }
        s.live = true
        s.provider = try Provider.openAIConfiguration(from:URL(fileURLWithPath:".env.local"))
        s.provider.allowPublicWeb = true
        s.pace = .fast
        s.draft = prompt
        s.start(entry:.typed)
        let desk = s.researchBrowser
        var expectedURL = "", seen = Set<URL>()
        var prices = [Int]()
        var approvals = 0
        var printed = 0
        func printProgress() {
            for event in s.events.dropFirst(printed) {
                if event.title.hasPrefix("Auto") || event.title.hasPrefix("Observed") || event.title.contains("verified") ||
                   event.title.contains("continue") || event.title.contains("paused") {
                    print(event.title,event.title.contains("continue") ? event.detail : "")
                }
            }
            printed = s.events.count
        }
        let deadline = ContinuousClock.now.advanced(by:.seconds(280))
        while s.phase.active {
            printProgress()
            if s.phase == .sharing || s.phase == .reviewing { approvals += 1 }
            guard ![.sharing,.reviewing,.paused].contains(s.phase), ContinuousClock.now < deadline, s.calls <= 9
                else { throw Problem("Unexpected approval, pause or budget reached. \(s.question)") }
            if let view = desk.view, let url = view.url, desk.ready, s.phase == .planning, seen.insert(url).inserted {
                if name == "compare", prices.count < 2 {
                    let category = prices.isEmpty ? "Travel" : "Mystery"
                    let query = """
                    if(document.querySelector('h1')?.innerText.trim()!==category)return null;
                    return Math.round(Number(document.querySelector('article.product_pod .price_color').innerText.slice(1))*100);
                    """
                    if let cents = try await view.callAsyncJavaScript(query,arguments:["category":category],in:nil,contentWorld:.defaultClient) as? Int {
                        prices.append(cents)
                        expectedURL = url.absoluteString
                    }
                }
                let script = """
                if (task==='catalog' && document.querySelector('h1')?.innerText.trim()==='Travel') {
                  const list=Array.from(document.querySelectorAll('article.product_pod'),p=>({
                    href:p.querySelector('h3 a').href, price:Number(p.querySelector('.price_color').innerText.slice(1))
                  }));
                  return list.sort((a,b)=>a.price-b.price)[0]?.href || '';
                }
                if (task==='author' && location.pathname==='/page/2/')
                    return document.querySelector('.quote .author + a')?.href || '';
                if (task==='stories' && location.pathname==='/success-stories/')
                    return document.querySelector('h2.widget-title a[href^="/success-stories/"]')?.href || '';
                return '';
                """
                if let result = try await view.callAsyncJavaScript(script,arguments:["task":name],in:nil,contentWorld:.defaultClient) as? String,
                   !result.isEmpty { expectedURL = result }
            }
            try await Task.sleep(for:.milliseconds(80))
        }
        printProgress()
        print("Outcome",s.phase.rawValue,"calls",s.calls,"steps",s.steps,"reviews",approvals)
        print("Answer",s.answer)
        guard let view = desk.view, !expectedURL.isEmpty,
              view.url?.absoluteString == expectedURL || view.url?.absoluteString == expectedURL + "/", s.steps>=2,
              s.phase == .unverified, !s.answer.isEmpty, seen.count >= 3,
              s.events.filter({ $0.title.contains("verified by readback") }).count == s.steps else {
            throw Problem("Missing expected navigation or verified action.")
        }
        let oracle = #"""
        const text=q=>document.querySelector(q)?.innerText.trim() || '';
        if(task==='catalog')return [text('h1'),text('.price_color').slice(1),text('.availability').match(/\d+/)?.[0]||''];
        if(task==='author')return [text('.author-title'),text('.author-born-date'),text('.author-born-location').replace(/^in /,'')];
        return [text('h1')];
        """#
        var facts = [String]()
        if name == "compare" {
            guard prices.count == 2 else { throw Problem("Missing source prices.") }
            facts = (prices + [abs(prices[0]-prices[1])]).map { String(format:"%.2f",Double($0)/100) }
            guard let a = s.answer.range(of:facts[0]), s.answer[a.upperBound...].contains(facts[1]) else { throw Problem("Prices out of order.") }
        } else {
            facts = try await view.callAsyncJavaScript(oracle,arguments:["task":name],in:nil,contentWorld:.defaultClient) as? [String] ?? []
        }
        print("DOM",facts)
        guard !facts.isEmpty, facts.allSatisfy({ value in
            if Int(value) != nil { return s.answer.range(of:"(?<![0-9.])"+value+"(?![0-9.])",options:.regularExpression) != nil }
            return !value.isEmpty && s.answer.localizedCaseInsensitiveContains(value)
        }) else {
            throw Problem("Answer did not match the rendered facts.")
        }
        print("PASS",name,"independent link and document checks")
    }

    static func main() async {
        NSApplication.shared.setActivationPolicy(.accessory)
        let s = Session()
        defer { s.stop(); s.researchBrowser.clear() }
        do { try await run(CommandLine.arguments.dropFirst().first ?? "",s) }
        catch {
            print("FAIL",(error as? Problem)?.message ?? "WebKit or configuration error",s.phase.rawValue,s.calls,s.steps)
            if let review = s.review { print("Review",review.label) }
            s.stop()
            s.researchBrowser.clear()
            exit(1)
        }
    }
}
