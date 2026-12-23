import WebKit

@main enum SiteRun {
    @MainActor static func main() async {
        NSApplication.shared.setActivationPolicy(.accessory)
        let s = Session()
        s.live = true
        s.webMode = true
        s.provider.local = true
        do {
            try s.browser.open("https://www.w3.org/WAI/ARIA/apg/patterns/accordion/examples/accordion/")
            for _ in 0..<300 where !s.browser.ready { try await Task.sleep(for:.milliseconds(100)) }
            try await Task.sleep(for:.seconds(1))
            let before = try await s.browser.observe()
            print("W3C",before.controls.count,before.truncated,before.controls.filter({ $0.label.contains("Shipping") }).map({ [$0.role,$0.label,$0.actions.description] }))
            func open() async throws -> Bool {
                try await s.browser.view.evaluateJavaScript("Array.from(document.querySelectorAll('button')).find(b=>b.textContent.includes('Shipping Address'))?.getAttribute('aria-expanded')") as? String == "true"
            }
            guard !(try await open()) else { throw Problem("Sample already open") }
            s.draft = "Scroll to reveal the Shipping Address button. Then press the Shipping Address button to expand it. Do nothing else."
            s.start()
            let deadline = Date().addingTimeInterval(120)
            while Date() < deadline && s.phase.active {
                if s.phase == .sharing {
                    if s.steps >= 2 { break }
                    s.share(s.shareID,continuous:true)
                }
                if s.phase == .reviewing, let r = s.review {
                    print(r.proposal)
                    guard r.item.label == "Shipping Address", r.item.role == "Web button",
                          [.press,.reveal].contains(r.proposal.operation),s.steps<2 else { throw Problem("Unexpected operation") }
                    s.approve(r.id,confirmed:true)
                }
                try await Task.sleep(for:.milliseconds(130))
            }
            guard try await open(), s.steps == 2, s.events.contains(where:{ $0.title.hasPrefix("Auto · Reveal") }) else { throw Problem("Accordion not expanded") }
            print("PASS live W3C site, Apple model, reveal → approved press, real aria-expanded false → true")
            s.stop()
        } catch {
            print("FAIL",error)
            for e in s.events { print(e.title,e.detail) }
            exit(1)
        }
    }
}
