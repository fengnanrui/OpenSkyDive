import WebKit
import Combine

struct SignInRequired: Error {}
struct PageBusy: Error {}

@MainActor private final class FrameRelay: NSObject, WKScriptMessageHandler {
    weak var owner: WebDesk?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        owner?.register(message)
    }
}

/// A dedicated ephemeral browser. The planner never receives JavaScript access.
@MainActor final class WebDesk: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    struct Surface: Identifiable {
        let id: String
        let origin: String
        let frame: WKFrameInfo
    }
    @Published private(set) var surfaces = [Surface]()
    @Published private(set) var selection: String?
    @Published private(set) var manual = false
    @Published private(set) var currentSite = ""
    @Published private(set) var blocked = ""
    private var loginSites = Set<String>()
    private var frameSites = Set<String>()
    private var targetFrame: Surface? { surfaces.first { $0.id == selection } }
    private var parentURL: URL?
    private var observedFrame: String?

    private func invalidate() {
        scope = UUID()
        observed = nil
        identities.removeAll()
        fingerprints.removeAll()
        page = ""
        parentURL = nil
        observedFrame = nil
    }

    func select(_ id:String?) throws {
        guard !manual, id == nil || surfaces.contains(where:{ $0.id == id }) else {
            throw Problem("Choose a current frame after signing in.")
        }
        selection = id
        invalidate()
    }

    func beginSignIn() {
        guard origin != nil, view != nil else { return }
        manual = true
        NotificationCenter.default.post(name:Notification.Name("TandemStopVoice"),object:nil)
        selection = nil
        invalidate()
        blocked = ""
        window?.makeKeyAndOrderFront(nil)
        updateTitle()
    }

    func endSignIn() throws {
        guard ready, origin != nil, Self.site(view.url) == origin else {
            throw Problem("Return to the original site and let it load before continuing.")
        }
        manual = false
        invalidate()
        updateTitle()
    }

    func clear() {
        view?.stopLoading()
        view?.navigationDelegate = nil
        view?.uiDelegate = nil
        window?.contentView = nil
        window?.orderOut(nil)
        view = nil
        origin = nil
        manual = false
        currentSite = ""
        blocked = ""
        surfaces = []
        selection = nil
        loginSites = []
        frameSites = []
        document = UUID()
        invalidate()
    }

    private func updateTitle() {
        currentSite = Self.site(view?.url) ?? origin ?? "Offline sample"
        window?.title = (manual ? "Private sign-in · " : "Tandem Web · ") + currentSite
    }

    fileprivate func register(_ message:WKScriptMessage) {
        let frame = message.frameInfo
        guard message.webView === view, !frame.isMainFrame, Self.site(view.url) == origin,
              let fields = message.body as? [String:String],
              let id = fields["id"], UUID(uuidString:id) != nil,
              let site = fields["site"], frameSites.contains(site),
              Self.site(frame.request.url) == site, surfaces.count < 30 else { return }
        // The document token lives only in the isolated script world. Never fall back
        // to the top frame if a selected subframe reloads or disappears.
        surfaces.removeAll { $0.origin == site }
        surfaces.append(Surface(id:id,origin:site,frame:frame))
        if selection != nil && targetFrame == nil { invalidate() }
    }

    private static let registration = #"""
    if (window !== top && parent === top && location.origin !== 'null') {
        const id = crypto.randomUUID();
        globalThis.tandemDocument = id;
        window.webkit.messageHandlers.tandemFrame.postMessage({id,site:location.origin});
    }
    """#

    private func allows(_ url: URL?, main:Bool) -> Bool {
        guard let origin else { return url?.absoluteString == "about:blank" }
        guard let site = Self.site(url) else { return false }
        if site == origin { return true }
        if manual && loginSites.contains(site) { return true }
        return !main && frameSites.contains(site)
    }

    private static func sites(_ entries: String) throws -> Set<String> {
        let list = entries.split { $0 == "," || $0.isWhitespace }
        guard list.count <= 12 else { throw Problem("Limit each list to twelve trusted origins.") }
        return try Set(list.map { part in
            guard let url = URL(string:String(part)), let name = site(url), (url.path.isEmpty || url.path == "/"),
                  url.query == nil, url.fragment == nil else { throw Problem("Use exact HTTPS origins without paths, separated by spaces.") }
            return name
        })
    }
    private(set) var view: WKWebView!
    private var window: NSWindow?
    private var origin: String?
    private var document = UUID()
    private var observed: UUID?
    private var identities = [Int:UUID]()
    var ready: Bool { window?.isVisible == true && view != nil && !view.isLoading && view.url != nil }
    private(set) var scope = UUID()

    static func site(_ url: URL?) -> String? {
        guard let url, let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        #if TANDEM_FIXTURE
        if url.scheme == "http" && ["127.0.0.1","localhost"].contains(host), let port = url.port {
            return "http://\(host):\(port)"
        }
        #endif
        guard url.scheme == "https" else { return nil }
        return "https://" + host.lowercased() + (url.port.flatMap { $0 == 443 ? nil : ":\($0)" } ?? "")
    }

    func open(_ address: String, login:String = "", frames:String = "", privateStart:Bool = false) throws {
        let url = URL(string:address)
        guard address.isEmpty || Self.site(url) != nil else { throw Problem("Enter an HTTPS page or leave blank for the offline sample.") }
        let auth = try Self.sites(login), embedded = try Self.sites(frames)
        guard auth.isDisjoint(with:embedded) else { throw Problem("Keep identity providers out of the frame list.") }
        clear()
        origin = Self.site(url)
        manual = privateStart && origin != nil
        if manual { NotificationCenter.default.post(name:Notification.Name("TandemStopVoice"),object:nil) }
        loginSites = auth
        frameSites = embedded
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        if !frameSites.isEmpty {
            let relay = FrameRelay()
            relay.owner = self
            config.userContentController.add(relay,contentWorld:.defaultClient,name:"tandemFrame")
            config.userContentController.addUserScript(WKUserScript(source:Self.registration,injectionTime:.atDocumentStart,
                                                                   forMainFrameOnly:false,in:.defaultClient))
        }
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let web = WKWebView(frame:.zero,configuration:config)
        web.navigationDelegate = self
        web.uiDelegate = self
        view = web
        if window == nil {
            window = NSWindow(contentRect:NSRect(x:100,y:160,width:800,height:570),
                              styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
            window?.isReleasedWhenClosed = false
        }
        updateTitle()
        window?.contentView = web
        window?.makeKeyAndOrderFront(nil)
        if let url, origin != nil { web.load(URLRequest(url:url)) }
        else { web.loadHTMLString(Self.sample,baseURL:nil) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url
        let allowed = allows(url,main:action.targetFrame?.isMainFrame != false)
        if !allowed || action.targetFrame == nil { blocked = "Blocked navigation · " + (Self.site(url) ?? "unsupported address") }
        decisionHandler(allowed && action.targetFrame != nil && !action.shouldPerformDownload ? .allow : .cancel)
    }
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) { decisionHandler(.deny) }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let url = response.response.url
        let allowed = allows(url,main:response.isForMainFrame)
        decisionHandler(allowed && response.canShowMIMEType ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard webView === view else { return }
        document = UUID()
        surfaces = []
        invalidate()
        updateTitle()
    }
    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust ?
                            .performDefaultHandling : .cancelAuthenticationChallenge,nil)
    }

    private struct Row: Decodable {
        let id: Int, role: String, label: String, value: String
        let checked: Bool?, options: [String]?, expand: Bool?, reveal: Bool
    }
    private var fingerprints = [Int:String]()
    private var page = ""
    func observe(waitForUpdates:Bool = false) async throws -> SceneState {
        guard !manual else { throw SignInRequired() }
        if waitForUpdates {
            let deadline = ContinuousClock.now.advanced(by:.seconds(45))
            while ready, try await busy() {
                guard ContinuousClock.now < deadline else { throw PageBusy() }
                try await Task.sleep(for:.milliseconds(350))
            }
        }
        return try await readControls()
    }

    private func busy() async throws -> Bool {
        try Task.checkCancellation()
        try await checkPage()
        let script = """
        if (\(Self.sensitiveForm)) return "private";
        return document.readyState === 'loading' || !!document.querySelector('[aria-busy=true]') ? "busy" : "ready";
        """
        guard ready, !manual, selection == nil || targetFrame != nil else { throw Problem("Page or frame changed.") }
        let status = try await view.callAsyncJavaScript(script,arguments:[:],in:targetFrame?.frame,contentWorld:.defaultClient) as? String
        if status == "private" { throw SignInRequired() }
        return status == "busy"
    }

    private static let sensitiveForm = #"""
    (() => {
        const roots=[document];
        for (const root of roots) {
            if (root.querySelector('input[type=password],input[autocomplete~="one-time-code" i],input[autocomplete~="username" i],input[autocomplete*="cc-" i],input[autocomplete~="current-password" i],input[autocomplete~="new-password" i]')) return true;
            for (const element of root.querySelectorAll('*')) if (element.shadowRoot) roots.push(element.shadowRoot);
        }
        return false;
    })()
    """#

    private func checkPage() async throws {
        try Task.checkCancellation()
        guard ready else { throw Problem("Web workspace closed or still loading.") }
        guard !manual, Self.site(view.url) == origin else { throw SignInRequired() }
        if selection != nil && targetFrame == nil { throw Problem("The frame changed. Choose its current version.") }
        let before = scope
        let verify = """
        if (\(Self.sensitiveForm)) return "private";
        if (!site) return "ok";
        const matches = [...document.querySelectorAll('iframe')].filter(f=>{
            try {return new URL(f.src).origin === site} catch {return false}
        });
        if(matches.length!==1)return "ambiguous";
        const f=matches[0], r=f.getBoundingClientRect();
        if(r.width<4||r.height<4||getComputedStyle(f).opacity==='0'||
           (f.checkVisibility && !f.checkVisibility({checkOpacity:true,checkVisibilityCSS:true}))||
           document.elementFromPoint(r.x+r.width/2,r.y+r.height/2)!==f)return "hidden";
        return "ok";
        """
        let status = try await view.callAsyncJavaScript(verify,arguments:["site":targetFrame?.origin ?? ""],in:nil,contentWorld:.defaultClient) as? String
        guard ready, before == scope, !manual else { throw Problem("Web workspace changed or closed.") }
        if status == "private" { throw SignInRequired() }
        guard status == "ok" else { throw Problem("Expose one visible, unobstructed frame from that origin.") }
    }

    private func readControls() async throws -> SceneState {
        for _ in 0..<24 where view?.isLoading == true { try await Task.sleep(for:.milliseconds(100)) }
        let token = document
        let selected = selection
        try await checkPage()
        guard let view, token == document, selected == selection else { throw Problem("Web workspace changed or closed.") }
        let url = view.url
        let before = scope
        try Task.checkCancellation()
        guard ready, !manual, let result = try await view.callAsyncJavaScript(Self.bridge,arguments:["command":"read","frameID":selected ?? ""],in:targetFrame?.frame,
                contentWorld:.defaultClient) as? [String:Any],
              before == scope, token == document, ready, !manual, url == view.url, selected == selection else { throw Problem("Web workspace changed or closed.") }
        if result["private"] as? Bool == true { throw SignInRequired() }
        guard let rows = result["rows"] as? [String], let location = result["page"] as? String else { throw Problem("Unavailable frame.") }
        try Task.checkCancellation()
        if observed != token || page != location || parentURL != url || observedFrame != selected { invalidate() }
        observedFrame = selected
        parentURL = url
        var controls = [Control]()
        fingerprints.removeAll()
        for json in rows {
            let row = try JSONDecoder().decode(Row.self,from:Data(json.utf8))
            guard !Policy.sensitive(row.label+" "+row.value), !row.label.isEmpty,
                  !(row.options ?? []).contains(where:Policy.sensitive) else { continue }
            fingerprints[row.id] = json
            if identities[row.id] == nil { identities[row.id] = UUID() }
            controls.append(Control(id:row.id,role:"Web "+row.role,label:row.label,value:row.value,
                                    press:row.role == "button" || row.role == "link",replace:row.role == "field",
                                    checked:row.checked,expand:row.expand,reveal:row.reveal,options:row.options,identity:identities[row.id]))
        }
        observed = token
        page = location
        let destination = (origin ?? "Offline sample") + (targetFrame.map { " → Frame " + $0.origin } ?? "")
        return SceneState(app:"Tandem Web",window:destination,controls:controls,
                          truncated:result["partial"] as? Bool ?? true)
    }

    func apply(_ review: Review) async throws {
        let p = review.proposal, item = review.item
        try await checkPage()
        guard ready, observed == document, !manual, observedFrame == selection, parentURL == view.url, try p.validate(in:review.scene) == item,
              item.identity == identities[item.id], let expected = fingerprints[item.id],
              try Policy.check(p,item,in:review.scene) == review.risk else { throw Problem("Expired page approval.") }
        try Task.checkCancellation()
        let args: [String:Any] = ["command":p.operation.rawValue,"frameID":selection ?? "","target":item.id,"expected":expected,
                                  "locationBefore":page,"replacement":p.finalValue(for:item) ?? ""]
        guard try await view.callAsyncJavaScript(Self.bridge,arguments:args,in:targetFrame?.frame,contentWorld:.defaultClient) as? Bool == true else {
            throw Problem("Web control changed, disappeared or is covered. Review the page again.")
        }
    }

    // The isolated world holds node identities. Lookup, validation and action take
    // place in one synchronous turn. No site-provided selector or code is executed.
    private static let bridge = #"""
    if (frameID ? (window===top || parent!==top || globalThis.tandemDocument!==frameID) : window!==top) return false;
    if (\#(sensitiveForm)) return command==="read" ? {private:true} : false;
    const state = globalThis.tandemNodes ||= { ids:new WeakMap(), next:1 };
    const clean = s => (s||'').replace(/\s+/g,' ').trim();
    const rows = [], roots = [document];
    const nodes = new Map();
    let count = 0, partial = false;
    for(const root of roots) {
      for(const el of root.querySelectorAll('*')) {
        if(++count>4000 || rows.length>=64) {partial=true;break}
        if(el.shadowRoot) roots.push(el.shadowRoot);
        if(!el.matches('button,a[href],input,textarea,select,details,h1,h2,h3,output,[role=button],[role=status],th,td')) continue;
        if(el.matches(':disabled,[aria-disabled=true]') || el.closest('[inert],[hidden],[aria-hidden=true]') ||
          !el.getClientRects().length || (el.checkVisibility ? !el.checkVisibility({checkOpacity:true,checkVisibilityCSS:true}) :
          (getComputedStyle(el).visibility!=='visible'||getComputedStyle(el).opacity==='0'))) continue;
        const tag=el.localName;
        if(el.matches('h1,h2,h3') && el.querySelector('button,a[href]')) continue;
        if(tag==='input' && !['text','search','checkbox','button','submit'].includes(el.type)) continue;
        if(/password|passcode|one-time|credit|cc-|secret|token|密码|验证码|邮箱|email|手机号|银行卡/i.test([el.name,el.id,el.autocomplete,el.placeholder].join(' '))) continue;
        const node=tag==='details'? el.querySelector(':scope > summary') : el;
        if(!node)continue;
        const rect=node.getBoundingClientRect(), x=rect.left+rect.width/2, y=rect.top+rect.height/2;
        if(rect.width<2||rect.height<2)continue;
        let role='text',value='',options,checked,expand;
        const caption=el.labels?.[0];
        const name=caption && clean(Array.from(caption.childNodes).filter(n=>n!==el && !n.contains(el)).map(n=>n.textContent).join(' '));
        let label=clean(el.getAttribute('aria-label') || name || el.placeholder || el.title);
        if(tag==='select'){
          if(el.multiple || el.options.length>40)continue;
          role='select'; options=Array.from(el.options).filter(o=>!o.matches(':disabled')).map(o=>o.label);
          value=el.selectedOptions[0]?.label||'';
        } else if(tag==='details'){role='details';expand=!el.open;value=el.open?'Open':'Closed'}
        else if(tag==='input' && el.type==='checkbox'){role='checkbox';checked=el.checked}
        else if(tag==='button'||el.matches('[role=button],input[type=submit],input[type=button]')){role='button';label ||= clean(node.innerText||el.value)}
        else if(tag==='a'){role='link';let u;try{u=new URL(el.href)}catch{continue}
          if(u.protocol!=='https:'||u.origin!==location.origin||el.download||u.username||u.password)continue;
          value=u.pathname;
        } else if(tag==='input'||tag==='textarea'){
          if(el.readOnly||!label||el.value.length>400)continue;
          role='field';value=el.value;
        }
        label ||= clean(node.innerText);
        if(!label||label.length>120||value.length>400||options?.some(s=>s.length>90))continue;
        const top=root.elementFromPoint(x,y);
        const reveal=!(top && (top===node||node.contains(top)) && (!root.host||document.elementFromPoint(x,y)===root.host));
        if(!state.ids.has(el)) state.ids.set(el,state.next++);
        const id=state.ids.get(el);
        const signature=JSON.stringify({id,role,label,value,options,checked,expand,reveal,
          context:clean(el.closest('tr,li,article,fieldset')?.innerText).slice(0,300),
          type:el.type,href:el.href,action:el.form?.action,formAction:el.formAction,values:options?Array.from(el.options,o=>o.value):undefined});
        if(signature.length>8192){partial=true;continue}
        rows.push(signature);nodes.set(id,{el,signature,node,reveal,role});
      }
      if(partial)break;
    }
    if(command==='read')return {rows,page:location.href,partial};
    const hit=nodes.get(target);
    if(location.href!==locationBefore||!hit||hit.signature!==expected)return false;
    const {el,node,reveal,role}=hit;
    if(command==='reveal' && reveal){node.scrollIntoView({block:'center',inline:'center',behavior:'instant'});return true}
    if(reveal)return false;
    if(command==='expand'&&role==='details'&&!el.open){el.open=true;return true}
    if(command==='choose'&&role==='select'){
      const found=Array.from(el.options).filter(o=>!o.matches(':disabled')&&o.label===replacement);
      if(found.length!==1)return false;
      el.selectedIndex=found[0].index;
    }else if(['replace','append'].includes(command)&&role==='field'){el.value=replacement}
    else if((command==='press'&&['button','link'].includes(role))||
      (role==='checkbox'&&((command==='check'&&!el.checked)||(command==='uncheck'&&el.checked)))){el.click();return true}
    else return false;
    el.dispatchEvent(new Event('input',{bubbles:true,composed:true}));
    el.dispatchEvent(new Event('change',{bubbles:true}));
    return true;
    """#

    static let sample = """
    <!doctype html><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src 'none';style-src 'unsafe-inline';script-src 'unsafe-inline'">
    <style>body{background:#f3f7f6;color:#152e31;font:18px system-ui;margin:48px auto;max-width:580px}details{padding:22px;background:white;margin:18px 0;border-radius:14px}summary{cursor:pointer;font-weight:600}select,button,input{font:inherit;margin:14px;padding:8px}button{background:#016663;border:none;color:white;border-radius:9px}output{display:block;margin-top:12px}</style>
    <h1>Supply desk</h1><p>Offline example · No order will be sent.</p>
    <details><summary>Catalog</summary>
    <details><summary>Filters</summary>
    <label>Region<select><option>All</option><option>West</option><option>East</option></select></label>
    <div id="results"></div></details></details>
    <script>
    const select=document.querySelector('select'), results=document.querySelector('#results');
    select.onchange=()=>{results.innerHTML='<label>Product<input type="search"></label><button>Show stock</button><output>Ready</output>';
      results.querySelector('button').onclick=()=>{results.querySelector('output').textContent=select.value+' stock: '+(select.value==='West'?42:18)}};
    </script>
    """
}
