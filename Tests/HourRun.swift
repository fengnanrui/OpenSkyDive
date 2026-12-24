import WebKit

/// The fixture publishes real local load samples on a monotonic clock. It never
/// opens a panel, picks an action or supplies an answer to the model.
@main enum HourRun {
    @MainActor static func main() async {
        NSApplication.shared.setActivationPolicy(.accessory)
        let activity = ProcessInfo.processInfo.beginActivity(options:.userInitiated, reason:"OpenSkyDive hourly acceptance run")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let s = Session()
        s.live = true
        s.webMode = true
        s.provider.local = true
        s.extended = true
        s.extendedMinutes = 75
        let count = 90
        let interval = 40
        do {
            try s.browser.open("")
            try await Task.sleep(for:.seconds(1))
            let view = s.browser.view!
            view.loadHTMLString("""
              <!doctype html><meta charset="utf-8">
              <style>body{font:18px system-ui;margin:24px}summary{padding:8px}</style>
              <h2>Local load reports</h2><main></main>
              <script>
              const list = document.querySelector('main'), opened = [], loads = [];
              function next(i){
                const section = document.createElement('details');
                section.innerHTML = '<summary>Report '+i+'</summary>';
                list.append(section);
                new MutationObserver(()=>{
                  if(section.open){
                    opened.push(i);
                    list.setAttribute('aria-busy','true');
                  }
                }).observe(section,{attributes:true,attributeFilter:['open']});
              }
              function sample(i,load,limit){
                if(opened.length!==i || opened[i-1]!==i || loads.length!==i-1) return false;
                loads.push(load);
                if(list.children.length>1)list.firstElementChild.remove();
                list.lastElementChild.insertAdjacentHTML('beforeend','<output>Load '+load+'</output>');
                if(i<limit) next(i+1);
                else list.insertAdjacentHTML('beforeend','<h2>Complete. Peak load: '+Math.max(...loads)+'</h2>');
                list.setAttribute('aria-busy','false');
                return true;
              }
              next(1)
              </script>
              """,baseURL:nil)
            try await Task.sleep(for:.seconds(1))
            s.draft = "Expand every closed Report section in sequence. After all 90 reports are open, tell me the final peak load as a number."
            let start = ContinuousClock.now
            func elapsed() -> Int { Int(start.duration(to:.now).components.seconds) }
            var values = [Int]()
            var shared = false
            print("Start",Date(),"cadence",interval,"seconds")
            s.start()
            guard s.minutes == 75 else { throw Problem("Time budget not locked") }
            while s.phase.active && elapsed()<4460 {
                if s.phase == .sharing && !shared {
                    s.share(s.shareID,continuous:true)
                    shared = true
                } else if [.paused,.sharing,.reviewing].contains(s.phase) { break }
                let i = values.count+1
                if i<=count && s.steps == i && elapsed()>=i*interval {
                    var raw = 0.0
                    guard getloadavg(&raw,1)==1 else { throw Problem("Missing local load sample") }
                    let value = Int((raw*100).rounded())
                    let ok = try await view.callAsyncJavaScript("return sample(i,v,n)",arguments:["i":i,"v":value,"n":count],in:nil,contentWorld:.page)
                    guard ok as? Bool == true else { throw Problem("Panel receipt missing") }
                    values.append(value)
                    print("Elapsed",elapsed(),"steps",s.steps,"calls",s.calls,"load x100",value)
                }
                try await Task.sleep(for:.milliseconds(200))
            }
            let opened = try await view.evaluateJavaScript("opened") as? [Int]
            let measured = try await view.evaluateJavaScript("loads") as? [Int]
            guard let peak = values.max(), values.count==count, opened==Array(1...count), measured==values,
                  s.steps==count, s.calls==count+1, elapsed()>=3600, !s.phase.active,
                  s.events.filter({ $0.title.hasPrefix("Auto ·") }).count == count,
                  s.answer.split(whereSeparator:{ !$0.isNumber }).contains(Substring(String(peak))) else {
                throw Problem("Incomplete hour, missing actions or wrong peak")
            }
            print("PASS",Date(),elapsed(),"seconds",s.steps,"automatic expansions",s.calls,"Apple model calls, peak",peak,"answer",s.answer)
        } catch {
            print("FAIL",error,s.phase,s.answer)
            for e in s.events.suffix(8) { print(e.title,e.detail) }
            exit(1)
        }
    }
}
