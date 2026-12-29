import WebKit

@main struct ReadingRun {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let configuration=WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let web=WKWebView(frame:NSRect(x:0,y:0,width:700,height:500),configuration:configuration)
        let html="""
        <main>
        <h1>Guide</h1>
        <p>Visible excerpt</p>
        <p hidden>Hidden</p>
        <p>Part <span aria-hidden="true">Omitted</span></p>
        <form><p>Editor text</p><input value="Draft"></form>
        <div contenteditable><p>Unsaved</p></div>
        <table><tr><td>Plan</td><td>12</td></tr></table>
        <div contenteditable="true" role="textbox" class="cm-content" aria-readonly="true" data-language="swift"><div class="cm-line">print(1)</div><div class="cm-line" hidden>Private</div></div>
        <div contenteditable="true" role="textbox" class="cm-content" data-language="swift"><div class="cm-line">Unsaved</div></div>
        <x-result></x-result>
        <a href="/docs/b">Next</a>
        <a href="/docs/c" download>Download</a>
        <a href="https://elsewhere.example/docs/d">External</a>
        <a href="/docs/e" onclick="return false">Action</a>
        <iframe srcdoc="<p>Embedded</p>"></iframe>
        </main>
        """
        web.loadHTMLString(html,baseURL:URL(string:"https://example.org/docs/start"))
        for _ in 0..<100 where web.isLoading {try await Task.sleep(for:.milliseconds(50))}
        let js=try String(contentsOfFile:"Ports/shared/read.js",encoding:.utf8)
        let insert="document.querySelector('x-result').attachShadow({mode:'open'}).innerHTML='<p>Rendered later</p>';true"
        _=try await web.evaluateJavaScript(insert)
        let raw=try await web.callAsyncJavaScript("return "+js,arguments:[:],in:nil,contentWorld:.defaultClient)
        guard let result=raw as? [String:Any],let blocks=result["blocks"] as? [String],
              blocks==["Guide","Visible excerpt","Plan 12","print(1)","Rendered later"] else {
            print("FAIL document filter",raw ?? "none");exit(1)
        }
        print("PASS script-rendered table and shadow text without hidden content, editor or frame")
        guard let links=result["links"] as? [[String:String]],links.count==1,
              links.first?["href"]=="https://example.org/docs/b" else {print("FAIL article links");exit(1)}
        print("PASS no cross-origin, handler or download links")
        let region=try String(contentsOfFile:"Ports/shared/region.js",encoding:.utf8)
        let visible=try await web.callAsyncJavaScript("""
            const regions=\(region)
            const canvas=document.createElement('canvas'), cover=document.createElement('button')
            canvas.style='position:fixed;left:0;top:0;width:300px;height:200px'
            cover.style='position:fixed;left:0;top:0;width:60px;height:50px;opacity:0'
            document.body.append(canvas,cover)
            const ok=regions([500,500])?.regions.length===1 && regions([100,100])===null
            canvas.remove()
            cover.remove()
            return ok
            """,arguments:[:],in:nil,contentWorld:.defaultClient)
        guard visible as? Bool==true else {print("FAIL covered canvas point");exit(1)}
        print("PASS transparent overlay blocks a corner tap despite a visible center")
        let search=try String(contentsOfFile:"Ports/shared/search.js",encoding:.utf8)
        let fill=try await web.callAsyncJavaScript("""
            const fill=\(search)
            document.body.insertAdjacentHTML("beforeend",'<form action="/search"><input type="search" name="q"></form>')
            const box=document.querySelector('input[name=q]')
            if (fill('first',location.href + '/other') !== null || box.value) return false
            if (fill('AWS',location.href) !== 'q' || box.value !== 'AWS') return false
            if (fill('overwrite',location.href) !== null || box.value !== 'AWS') return false
            box.value=''
            document.querySelector('input').type='password'
            return fill('secret',location.href) === null && !box.value
            """,arguments:[:],in:nil,contentWorld:.defaultClient)
        guard fill as? Bool==true else {print("FAIL article field guards");exit(1)}
        print("PASS exact article, no overwrite, no submit, no protected form")
        _=try await web.evaluateJavaScript("document.querySelector('input').type='password'; true")
        let protected=try await web.callAsyncJavaScript("return "+js,arguments:[:],in:nil,contentWorld:.defaultClient)
        guard protected is NSNull || protected==nil else {print("FAIL login detection");exit(1)}
        print("PASS password prevents document capture")
    }
}
