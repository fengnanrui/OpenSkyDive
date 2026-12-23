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
        rebuiltCandidate = nil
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
        let checked: Bool?, options: [String]?, expand: Bool?, reveal: Bool, selectKey: String?
    }
    private var fingerprints = [Int:String]()
    private var rebuiltCandidate: (id:UUID,key:String)?
    private func selectKey(_ id:Int) -> String? {
        guard let raw = fingerprints[id] else { return nil }
        return try? JSONDecoder().decode(Row.self,from:Data(raw.utf8)).selectKey
    }

    /// A matching replacement can explain the visible selection. Never transfer
    /// node identity or approval, and never let this restore continuous access.
    func hasRebuiltSelection(_ pending:Review?, in scene:SceneState) -> Bool {
        defer { rebuiltCandidate = nil }
        guard let candidate = rebuiltCandidate, let pending, pending.id == candidate.id,
              !scene.truncated, !pending.scene.truncated, pending.proposal.operation == .choose,
              pending.item.role == "Web select", !scene.controls.contains(where:{ $0.id == pending.item.id }) else { return false }
        let matches = scene.controls.filter { $0.role == pending.item.role && $0.label == pending.item.label }
        guard matches.count == 1, let current = matches.first, current.options == pending.item.options,
              current.value == pending.proposal.text else { return false }
        return selectKey(current.id) == candidate.key
    }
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
        guard let loadingView = view else { throw Problem("Web workspace closed.") }
        let deadline = ContinuousClock.now.advanced(by:.seconds(15))
        while loadingView.isLoading {
            guard view === loadingView, window?.isVisible == true else { throw Problem("Web workspace changed or closed.") }
            guard !manual else { throw SignInRequired() }
            guard ContinuousClock.now < deadline else { throw PageBusy() }
            try await Task.sleep(for:.milliseconds(150))
        }
        guard view === loadingView else { throw Problem("Web workspace changed or closed.") }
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

    private func arguments(for review:Review) throws -> [String:Any] {
        let p = review.proposal, item = review.item
        guard ready, observed == document, !manual, observedFrame == selection, parentURL == view.url, try p.validate(in:review.scene) == item,
              item.identity == identities[item.id], let expected = fingerprints[item.id],
              try Policy.check(p,item,in:review.scene) == review.risk else { throw Problem("Expired page approval.") }
        try Task.checkCancellation()
        return ["command":p.operation.rawValue,"frameID":selection ?? "","target":item.id,"expected":expected,
                "locationBefore":page,"replacement":p.finalValue(for:item) ?? ""]
    }

    /// Locate the pending target without mutating the document or moving the pointer.
    func outline(_ review:Review) async throws -> CGRect {
        try await checkPage()
        var args = try arguments(for:review)
        args["command"] = "locate"
        let token = scope
        let unavailable = Problem("Target moved or is not visible. Inspect again.")
        guard let view, let box = try await view.callAsyncJavaScript(Self.bridge,arguments:args,in:targetFrame?.frame,
                    contentWorld:.defaultClient) as? [Double], box.count == 6, token == scope, ready else { throw unavailable }
        var rect = CGRect(x:box[0],y:box[1],width:box[2],height:box[3])
        var width = box[4], height = box[5]
        guard width>0,height>0 else { throw unavailable }
        if let child = targetFrame {
            let geometry = """
            const matches = [...document.querySelectorAll('iframe')].filter(f=>{try{return new URL(f.src).origin===site}catch{return false}});
            if(matches.length!==1)return null;
            const f=matches[0], r=f.getBoundingClientRect();
            if(!f.clientWidth||!f.clientHeight||Math.abs(r.width-f.offsetWidth)>1||Math.abs(r.height-f.offsetHeight)>1)return null;
            for(let p=f;p;p=p.parentElement)if(getComputedStyle(p).transform!=='none')return null;
            return [r.x+f.clientLeft,r.y+f.clientTop,f.clientWidth,f.clientHeight,innerWidth,innerHeight];
            """
            guard let frame = try await view.callAsyncJavaScript(geometry,arguments:["site":child.origin],in:nil,
                    contentWorld:.defaultClient) as? [Double], frame.count==6, token==scope else { throw unavailable }
            rect = rect.applying(CGAffineTransform(scaleX:frame[2]/width,y:frame[3]/height)).offsetBy(dx:frame[0],dy:frame[1])
            width = frame[4]
            height = frame[5]
        }
        try await checkPage()
        guard token==scope, width>0, height>0, let window = view.window, let primary = NSScreen.screens.first else { throw unavailable }
        rect = rect.applying(CGAffineTransform(scaleX:view.bounds.width/width,y:view.bounds.height/height))
        if !view.isFlipped { rect.origin.y = view.bounds.height-rect.maxY }
        guard !rect.isEmpty, view.bounds.contains(rect) else { throw unavailable }
        let screen = window.convertToScreen(view.convert(rect,to:nil))
        return CGRect(x:screen.minX,y:primary.frame.maxY-screen.maxY,width:screen.width,height:screen.height)
    }

    func apply(_ review: Review) async throws {
        try await checkPage()
        let args = try arguments(for:review)
        let p = review.proposal, item = review.item
        let previousScope = scope
        let key = p.operation == .choose ? selectKey(item.id) : nil
        rebuiltCandidate = nil
        guard try await view.callAsyncJavaScript(Self.bridge,arguments:args,in:targetFrame?.frame,contentWorld:.defaultClient) as? Bool == true else {
            throw Problem("Web control changed, disappeared or is covered. Review the page again.")
        }
        if let key, scope == previousScope { rebuiltCandidate = (review.id,key) }
    }

    // The isolated world holds node identities. Lookup, validation and action take
    // place in one synchronous turn. No site-provided selector or code is executed.
    private static let bridge = #"""
    if (frameID ? (window===top || parent!==top || globalThis.tandemDocument!==frameID) : window!==top) return false;
    if (\#(sensitiveForm)) return command==="read" ? {private:true} : false;
    const state = globalThis.tandemNodes ||= { ids:new WeakMap(), next:1 };
    const clean = s => (s||'').replace(/\s+/g,' ').trim();
    // Give repeated controls the name of their visible card, never a site-specific selector.
    function itemName(el) {
        let parent=el.parentElement;
        for(let depth=0;parent && depth<4;depth++,parent=parent.parentElement){
            const sibling=parent.previousElementSibling || parent.nextElementSibling;
            const repeated=sibling && parent.localName===sibling.localName && parent.className &&
                typeof parent.className==='string' && parent.className===sibling.className;
            if(!repeated && !parent.matches('article,li,tr,[role=listitem]'))continue;
            const headings=[...parent.querySelectorAll('h1,h2,h3,h4,[role=heading],a[href]')]
                .filter(n=>n!==el && !n.contains(el) && n.getClientRects().length)
                .map(n=>clean(n.innerText)).filter(t=>t && t.length<75);
            if(new Set(headings).size===1)return headings[0];
        }
        return '';
    }
    const rows = [], roots = [document];
    const nodes = new Map();
    let count = 0, partial = false;
    for(const root of roots) {
      for(const el of root.querySelectorAll('*')) {
        if(++count>4000 || rows.length>=64) {partial=true;break}
        if(el.shadowRoot) roots.push(el.shadowRoot);
        const price=el.matches('[itemprop=price],[class*="price" i]') && !el.childElementCount &&
            /^[£€¥$₹]\s*\d+(?:[.,]\d{1,2})?$/.test(clean(el.innerText));
        if(!price && !el.matches('button,a[href],input,textarea,select,details,h1,h2,h3,output,[role=button],[role=status],[role=heading],th,td')) continue;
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
        const refs=(el.getAttribute('aria-labelledby')||'').split(/\s+/).slice(0,5)
          .map(id=>id && root.getElementById(id)).filter(n=>n && n.getClientRects().length).map(n=>n.innerText).join(' ');
        let label=clean(el.getAttribute('aria-label') || refs || name || el.placeholder || el.title);
        if(tag==='a' && el.hasAttribute('href')){
          let dest;try{dest=new URL(el.href)}catch{continue}
          if(dest.protocol!=='https:'||dest.origin!==location.origin||el.hasAttribute('download')||dest.username||dest.password)continue;
        }
        if(tag==='select'){
          if(el.multiple || el.options.length>40)continue;
          role='select'; options=Array.from(el.options).filter(o=>!o.matches(':disabled')).map(o=>o.label);
          value=el.selectedOptions[0]?.label||'';
        } else if(tag==='details'){role='details';expand=!el.open;value=el.open?'Open':'Closed'}
        else if(tag==='input' && el.type==='checkbox'){role='checkbox';checked=el.checked}
        else if(tag==='button'||el.matches('[role=button],input[type=submit],input[type=button]')){
          role='button';label ||= clean(node.innerText||el.value);
          if(label && !clean(node.innerText) && node.querySelector('img[alt]'))label='Image · '+label;
          const owner=itemName(el);
          if(label && owner && !label.includes(owner))label+=' · '+owner;
        } else if(tag==='a'){
          role='link';value=el.pathname;
          if(!clean(node.innerText) && node.querySelector('img[alt]'))label='Image · '+(label || clean(node.querySelector('img[alt]').alt));
        } else if(tag==='input'||tag==='textarea'){
          if(el.readOnly||!label||el.value.length>400)continue;
          role='field';value=el.value;
        }
        label ||= clean(node.innerText);
        if(price && role==='text'){const owner=itemName(el);if(owner){value=label;label=owner+' price'}}
        if(!label||label.length>120||value.length>400||options?.some(s=>s.length>90))continue;
        const top=root.elementFromPoint(x,y);
        const reveal=!(top && (top===node||node.contains(top)) && (!root.host||document.elementFromPoint(x,y)===root.host));
        if(!state.ids.has(el)) state.ids.set(el,state.next++);
        const id=state.ids.get(el);
        const selectKey=role==='select' && (el.id||el.name||el.getAttribute('aria-label')) ?
          JSON.stringify([el.id,el.name,el.getAttribute('aria-label'),el.form?.action,el.form?.id,
            itemName(el),Array.from(el.options,o=>[o.value,o.label,o.matches(':disabled')])]) : undefined;
        const signature=JSON.stringify({id,role,label,value,options,checked,expand,reveal,selectKey,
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
    if(command==='locate'){
      if(reveal)return false;
      const r=node.getBoundingClientRect();
      return [r.left,r.top,r.width,r.height,innerWidth,innerHeight];
    }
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
