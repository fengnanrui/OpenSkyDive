import WebKit

@main enum LongRun {
    @MainActor static func main() async {
        NSApplication.shared.setActivationPolicy(.accessory)
        let session = Session()
        session.live = true
        session.webMode = true
        session.provider.local = true
        session.extended = true
        let slow = !CommandLine.arguments.contains("fast")
        let start = Date()
        do {
            try session.browser.open("")
            try await Task.sleep(for:.seconds(1))
            session.browser.view.loadHTMLString("""
              <!doctype html><meta charset="utf-8">
              <style>body{font:16px system-ui;margin:20px}summary{padding:2px}</style>
              <h2>Inventory reports</h2><main></main>
              <script>
              const list = document.querySelector('main');
              function batch(i){
                const section=document.createElement('details');
                section.innerHTML='<summary>Report '+i+'</summary>';
                list.append(section);
                section.addEventListener('toggle',()=>{
                  if(!section.open)return;
                  list.setAttribute('aria-busy','true');
                  setTimeout(()=>{
                    if(i<16) batch(i+1);
                    else list.insertAdjacentHTML('beforeend','<output>Final inventory: 73</output>');
                    list.setAttribute('aria-busy','false');
                  },\(slow ? 19000 : 700))
                },{once:true})
              }
              batch(1)
              </script>
              """,baseURL:nil)
            try await Task.sleep(for:.seconds(1))
            session.draft = "Expand every closed Report section in sequence until all 16 are open. Then tell me the final inventory."
            session.start()
            var shared = false, n = 0
            while session.phase.active && Date().timeIntervalSince(start)<850 {
                if session.phase == .sharing && !shared {
                    session.share(session.shareID,continuous:true)
                    shared = true
                } else if [.paused,.sharing,.reviewing].contains(session.phase) { break }
                if n != session.steps {
                    n = session.steps
                    print("Elapsed",Int(Date().timeIntervalSince(start)),"s · accepted",n,"calls",session.calls)
                }
                try await Task.sleep(for:.milliseconds(180))
            }
            let count = try await session.browser.view.evaluateJavaScript("document.querySelectorAll('details[open]').length") as? Int
            let text = try await session.browser.view.evaluateJavaScript("document.querySelector('output')?.textContent") as? String
            let elapsed = Int(Date().timeIntervalSince(start))
            guard count == 16, text == "Final inventory: 73", session.steps == 16, session.answer.contains("73"),
                  (!slow || elapsed>300), !session.phase.active else { throw Problem("Incomplete report inspection") }
            print("PASS Apple model",session.calls,"calls",elapsed,"seconds, 16 independent open panels, DOM and answer agree",session.answer)
        } catch {
            print("FAIL",error,session.phase,session.answer)
            for e in session.events.suffix(10) { print(e.title,e.detail) }
            exit(1)
        }
    }
}
