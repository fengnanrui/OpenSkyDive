import WebKit

/// A dedicated ephemeral browser. The planner never receives JavaScript access.
@MainActor final class WebDesk: NSObject, WKNavigationDelegate, WKUIDelegate {
    private(set) var view: WKWebView!
    private var window: NSWindow?
    private var origin: String?
    private var document = UUID()
    private var observed: UUID?
    private var identities = [Int:UUID]()
    var ready: Bool { window?.isVisible == true && view != nil && !view.isLoading && view.url != nil }
    private(set) var scope = UUID()

    static func site(_ url: URL?) -> String? {
        guard let url, url.scheme == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        return "https://" + host.lowercased() + (url.port.map { ":\($0)" } ?? "")
    }

    func open(_ address: String) throws {
        let url = URL(string:address)
        guard address.isEmpty || Self.site(url) != nil else { throw Problem("Enter an HTTPS page or leave blank for the offline sample.") }
        origin = Self.site(url)
        document = UUID()
        view?.stopLoading()
        view?.navigationDelegate = nil
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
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
        window?.title = "Tandem Web · " + (origin ?? "Offline sample")
        window?.contentView = web
        window?.makeKeyAndOrderFront(nil)
        if let url, origin != nil { web.load(URLRequest(url:url)) }
        else { web.loadHTMLString(Self.sample,baseURL:nil) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url
        let allowed = origin.map { Self.site(url) == $0 } ?? (url?.absoluteString == "about:blank")
        decisionHandler(allowed && action.targetFrame != nil && !action.shouldPerformDownload ? .allow : .cancel)
    }
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) { decisionHandler(.deny) }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let url = response.response.url
        let allowed = origin.map { Self.site(url) == $0 } ?? (url?.absoluteString == "about:blank")
        decisionHandler(allowed && response.canShowMIMEType ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        document = UUID()
        identities.removeAll()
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
    func observe() async throws -> SceneState {
        for _ in 0..<24 where view?.isLoading == true { try await Task.sleep(for:.milliseconds(100)) }
        let token = document
        guard ready, let result = try await view.callAsyncJavaScript(Self.bridge,arguments:["command":"read"],in:nil,
                contentWorld:.defaultClient) as? [String:Any],
              let rows = result["rows"] as? [String], let location = result["page"] as? String,
              token == document, ready else { throw Problem("Web workspace changed or closed.") }
        try Task.checkCancellation()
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
        if observed != token || page != location { scope = UUID() }
        observed = token
        page = location
        return SceneState(app:"Tandem Web",window:origin ?? "Offline sample",controls:controls,
                          truncated:result["partial"] as? Bool ?? true)
    }

    func apply(_ review: Review) async throws {
        let p = review.proposal, item = review.item
        guard ready, observed == document, try p.validate(in:review.scene) == item,
              item.identity == identities[item.id], let expected = fingerprints[item.id],
              try Policy.check(p,item,in:review.scene) == review.risk else { throw Problem("Expired page approval.") }
        try Task.checkCancellation()
        let args: [String:Any] = ["command":p.operation.rawValue,"target":item.id,"expected":expected,
                                  "locationBefore":page,"replacement":p.finalValue(for:item) ?? ""]
        guard try await view.callAsyncJavaScript(Self.bridge,arguments:args,in:nil,contentWorld:.defaultClient) as? Bool == true else {
            throw Problem("Web control changed, disappeared or is covered. Review the page again.")
        }
    }

    // The isolated world holds node identities. Lookup, validation and action take
    // place in one synchronous turn. No site-provided selector or code is executed.
    private static let bridge = #"""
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
