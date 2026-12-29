import WebKit

/// One ephemeral browser, one collection, one user request. The model can
/// reference a link by index but cannot supply a URL or script.
@MainActor final class DocumentReader:NSObject, NSWindowDelegate {
    private let session:Session
    private let browser=WebDesk()
    private let address=NSTextField(), goal=NSTextField(), frames=NSTextField()
    private let visual=NSButton(checkboxWithTitle:"Read visible image",target:nil,action:nil)
    private let status=NSTextView()
    private var displayedEndpoint=""
    private let info=NSTextField(wrappingLabelWithString:"")
    private var panel:NSWindow?
    private var run:Task<Void,Never>?
    private var generation=UUID()
    private var expected:URL?
    private var notes=[String]()
    private var visited=Set<URL>()
    private var request=""
    private let draft=NSButton(checkboxWithTitle:"TextEdit draft",target:nil,action:nil)
    private struct Search: Codable {
        let query:String,include:String
        func validate(_ request:String) throws {
            guard !query.isEmpty, [query,include].allSatisfy({ value in
                value.isEmpty || (request.contains(value) && !Policy.sensitive(value) &&
                value.range(of:#"^[\p{L}\p{N}][\p{L}\p{N} -]{0,63}$"#,options:.regularExpression) != nil)
            }) else {throw Problem("Give a literal search term and optional title filter.")}
        }
    }
    private var search:Search?
    private var resultsURL:URL?
    private var deadline=ContinuousClock.now
    private lazy var open=NSButton(title:"Open privately",target:self,action:#selector(loadSite))
    private lazy var start=NSButton(title:"Share & read",target:self,action:#selector(begin))
    private lazy var pause=NSButton(title:"Pause",target:self,action:#selector(hold))
    private lazy var stop=NSButton(title:"Stop",target:self,action:#selector(cancel))
    init(session:Session) {
        self.session=session
        super.init()
        for name in [Notification.Name("OpenSkyDiveStopReader"),NSApplication.willTerminateNotification] {
            NotificationCenter.default.addObserver(self,selector:#selector(cancel),name:name,object:nil)
        }
    }
    func show() {
        if let panel {refreshProvider();panel.makeKeyAndOrderFront(nil);return}
        let panel=NSWindow(contentRect:NSRect(x:80,y:80,width:550,height:386),
                           styleMask:[.titled,.closable],backing:.buffered,defer:false)
        self.panel=panel
        panel.delegate=self
        panel.isReleasedWhenClosed=false
        panel.title="OpenSkyDive · Read documents"
        func place(_ view:NSView,_ x:Int,_ y:Int,_ w:Int,_ h:Int) {
            view.frame=NSRect(x:x,y:y,width:w,height:h)
            panel.contentView?.addSubview(view)
        }
        address.placeholderString="HTTPS document or sign-in page"
        address.setAccessibilityLabel("Website")
        goal.placeholderString="What should I find across these documents?"
        goal.setAccessibilityLabel("Reading request")
        place(address,18,337,362,29);place(open,384,335,148,32)
        frames.placeholderString="Optional trusted HTTPS frame origins"
        frames.setAccessibilityLabel("Frame origins")
        place(frames,18,296,330,29);place(visual,357,296,183,29)
        place(goal,18,255,514,30)
        refreshProvider()
        place(info,20,199,510,50)
        place(start,16,162,150,32);place(pause,171,162,106,32);place(stop,279,162,92,32)
        place(draft,380,163,158,30)
        let scroll=NSScrollView()
        scroll.hasVerticalScroller=true
        status.isEditable=false
        status.textContainerInset=NSSize(width:8,height:7)
        status.font=NSFont.systemFont(ofSize:14)
        status.setAccessibilityLabel("Reading progress")
        scroll.documentView=status
        place(scroll,18,15,514,140)
        reset()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
    }
    func refreshProvider(){
        guard expected==nil else {return}
        displayedEndpoint=session.provider.endpoint
        let target=session.provider.local ? "Select an HTTPS model in Settings." :
            "\(session.provider.model) · \(session.provider.url?.host ?? "Check Settings")"
        info.stringValue="\(target)\nSign in first. From /, search this site using words in your request. Share titles, paths, excerpts and notes for up to 48 pages."
    }
    func suspend(){if run != nil {hold()}}
    func windowWillClose(_ notification:Notification) {
        cancel(); browser.clear(); panel=nil; status.string=""; goal.stringValue=""; address.stringValue=""
    }
    private func reset(){
        generation=UUID();run?.cancel();run=nil
        pause.isEnabled=false;stop.isEnabled=false
        goal.isEnabled=true;address.isEnabled=true;open.isEnabled=true;start.isEnabled=true
        visual.isEnabled=true;frames.isEnabled=true;search=nil;resultsURL=nil;draft.isEnabled=true;expected=nil;notes.removeAll();visited.removeAll();request="";provider=Provider()
    }
    @objc private func loadSite(){
        do {
            let url=address.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !url.isEmpty else {throw Problem("Enter an HTTPS address.")}
            try browser.open(url,frames:frames.stringValue,privateStart:true)
            status.string="Sign in privately. Use the home page to search, or open a document, then choose Share & read."
        } catch {status.string=error.localizedDescription}
    }
    @objc private func cancel(){
        guard expected != nil else{return}
        reset();status.string="Stopped."
    }
    @objc private func hold(){
        guard let expected else{return}
        if run != nil {
            generation=UUID();run?.cancel();run=nil;pause.title="Resume"
            status.string="Paused · \(notes.count) pages read"
        } else if browser.view?.url == expected && browser.ready {
            execute()
        } else {status.string="Return to the same page or stop."}
    }
    private var provider=Provider()
    @objc private func begin(){
        do {
            let command=goal.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
            let current=session.provider
            guard current.endpoint==displayedEndpoint else {throw Problem("Provider changed. Reopen Read documents.")}
            guard !current.local,current.url?.scheme=="https" else {throw Problem("Choose a remote HTTPS provider in Settings.")}
            try current.validate()
            guard !session.phase.active, !command.isEmpty,command.count<=2000,!Policy.sensitive(command),
                  browser.ready,let url=browser.view.url,try (visual.state == .on ? imageAllowed(url) : isHome(url) || allowed(url)) else {
                throw Problem("Enter a task and open the signed-in home page or a supported article.")
            }
            try browser.endSignIn()
            provider=current;request=command;expected=url;draft.isEnabled=false
            deadline = .now.advanced(by:.seconds(3600))
            visual.isEnabled=false;frames.isEnabled=false;goal.isEnabled=false;address.isEnabled=false;open.isEnabled=false;start.isEnabled=false
            pause.isEnabled=true;stop.isEnabled=true
            execute()
        } catch {status.string=error.localizedDescription}
    }
    private func resource(_ file:String) throws -> String {
        guard let url=Bundle.main.url(forResource:file,withExtension:nil) else {throw Problem("Missing reader resource.")}
        return try String(contentsOf:url,encoding:.utf8).trimmingCharacters(in:.whitespacesAndNewlines)
    }
    private func imageAllowed(_ url:URL)throws -> Bool {
        try url.scheme=="https" && !Policy.sensitive(url.absoluteString) &&
            url.path.lowercased().range(of:resource("restricted.txt"),options:.regularExpression)==nil
    }
    private func allowed(_ url:URL) throws -> Bool {
        let raw=url.absoluteString
        return try raw.count<=384 && !Policy.sensitive(raw) && raw.range(of:resource("route.txt"),options:.regularExpression) != nil &&
            url.path.lowercased().range(of:resource("restricted.txt"),options:.regularExpression) == nil
    }
    private struct Snapshot:Decodable {
        struct Link:Decodable {let name:String,href:String}
        let url:URL,title:String,blocks:[String],links:[Link]
    }
    private struct Decision:Decodable { let operation:String,summary:String,target:Int? }
    private func check(_ url:URL) throws {
        try Task.checkCancellation()
        guard browser.ready,browser.view.url==url,expected==url,!browser.manual,
              ContinuousClock.now < deadline else {throw Problem("Document changed or task expired.")}
    }
    private func snapshot(_ url:URL) async throws -> Snapshot {
        try check(url)
        let raw=try await browser.view.callAsyncJavaScript("return "+resource("read.js"),arguments:[:],in:nil,contentWorld:.defaultClient)
        try check(url)
        guard let data=raw as? [String:Any],let snap=try? JSONDecoder().decode(Snapshot.self,from:JSONSerialization.data(withJSONObject:data)),
              snap.url==url,!Policy.sensitive(snap.title) else {throw Problem("No readable document.")}
        return snap
    }
    private func isHome(_ url:URL) -> Bool {
        guard let origin=WebDesk.site(url) else {return false}
        return url.absoluteString==origin+"/"
    }
    private func find(_ url:URL) async throws {
        try check(url)
        let script="return "+(try resource("search.js"))+"(term)"
        let field=try await browser.view.callAsyncJavaScript(script,arguments:["term":NSNull()],in:nil,contentWorld:.defaultClient)
        try check(url)
        guard let field=field as? String,["q","term","query"].contains(field) else {throw Problem("No supported GET search box on this home page.")}
        status.string="Choosing search terms…"
        let query=try PlannerAPI.request(content:request,image:nil,instructions:resource("finder.txt"),provider:provider)
        let reply=try await PlannerAPI.send(query,responses:provider.responses)
        let plan=try JSONDecoder().decode(Search.self,from:PlannerAPI.output(reply,responses:provider.responses))
        try plan.validate(request)
        try check(url)
        let filled=try await browser.view.callAsyncJavaScript(script,arguments:["term":plan.query],in:nil,contentWorld:.defaultClient)
        try check(url)
        guard filled as? String==field, var target=URLComponents(url:url,resolvingAgainstBaseURL:false) else {throw Problem("Search field changed or already filled.")}
        target.path="/search"
        target.queryItems=[URLQueryItem(name:field,value:plan.query)]
        guard let next=target.url else {throw Problem("Invalid search.")}
        resultsURL=next;expected=next;search=plan
        status.string="Searching · \(plan.query) · \(plan.include)"
        browser.view.load(URLRequest(url:next))
    }
    private func openDraft(_ answer:String) throws {
        let text=answer.replacingOccurrences(of:"\n",with:" ")
        guard !Policy.sensitive(text) else {throw Problem("Draft withheld due to sensitive text.")}
        let process=Process(), input=Pipe()
        process.executableURL=URL(fileURLWithPath:"/usr/bin/open")
        process.arguments=["-f","-b","com.apple.TextEdit"]
        process.standardInput=input
        try process.run()
        try input.fileHandleForWriting.write(contentsOf:Data(answer.utf8))
        try input.fileHandleForWriting.close()
    }
    // Syntax highlighting and table hydration often replace a document
    // after didFinish. Wait for matching rendered samples before planning.
    private func settled(_ url:URL) async throws -> Snapshot {
        var last=try await snapshot(url)
        for _ in 0..<8 {
            try await Task.sleep(for:.milliseconds(400))
            let current=try await snapshot(url)
            if last.title==current.title && last.blocks==current.blocks && !current.blocks.isEmpty {
                return current
            }
            last=current
        }
        throw Problem("Document did not stabilize.")
    }
    // Take one frozen WKWebView snapshot. Both passes are limited to the
    // exact preview, even on dynamic dashboards or cross-origin embeds.
    private func inspect(_ url:URL) async throws {
        try check(url)
        let scope=browser.scope
        let script="document.readyState === 'complete' && !document.querySelector('input[type=password],input[autocomplete=one-time-code],input[autocomplete^=cc-]')"
        guard try await browser.view.callAsyncJavaScript("return "+script,arguments:[:],in:nil,contentWorld:.defaultClient) as? Bool == true else {
            throw Problem("Finish signing in and move away from sensitive forms.")
        }
        let cfg=WKSnapshotConfiguration()
        cfg.snapshotWidth=NSNumber(value:min(1250,Int(browser.view.bounds.width)))
        let snap=try await browser.view.takeSnapshot(configuration:cfg)
        try check(url)
        guard scope==browser.scope,let cg=snap.cgImage(forProposedRect:nil,context:nil,hints:nil),
              let data=NSBitmapImageRep(cgImage:cg).representation(using:.jpeg,properties:[.compressionFactor:0.86]),
              data.count<=4000000 else {throw Problem("Cannot verify this view.")}
        let frame=VisualFrame(jpeg:data,bounds:browser.view.bounds,scope:.window)
        let alert=NSAlert()
        alert.messageText="Share this page image with \(provider.url?.host ?? "")?"
        alert.informativeText="Two read-only passes on this image. Check for private data and embedded pages."
        let image=NSImageView(frame:NSRect(x:0,y:0,width:540,height:320))
        image.imageScaling = .scaleProportionallyUpOrDown
        image.image=NSImage(data:data)
        alert.accessoryView=image
        alert.addButton(withTitle:"Share image")
        alert.addButton(withTitle:"Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else {throw Problem("Cancelled.")}
        var evidence=""
        for phase in 1...2 {
            try check(url)
            guard scope==browser.scope else {throw Problem("Page changed.")}
            status.string=phase==1 ? "Reading the shared image…" : "Checking the evidence…"
            let input=try JSONSerialization.data(withJSONObject:["phase":phase,"goal":request,"observations":evidence])
            let query=try PlannerAPI.request(content:String(decoding:input,as:UTF8.self),image:frame,instructions:resource("inspect.txt"),provider:provider)
            let reply=try await PlannerAPI.send(query,responses:provider.responses)
            try check(url)
            let choice=try JSONDecoder().decode(Decision.self,from:PlannerAPI.output(reply,responses:provider.responses))
            guard scope==browser.scope,choice.operation=="done",!choice.summary.isEmpty,choice.summary.count<=2000,
                  !Policy.sensitive(choice.summary.replacingOccurrences(of:"\n",with:" ")) else {throw Problem("No verified answer from this image.")}
            evidence=choice.summary
        }
        status.string="done · snapshot\n"+evidence
        if draft.state == .on {try openDraft(evidence)}
        reset()
    }
    private func execute(){
        pause.title="Pause"
        let ticket=generation
        run=Task {
            do {
                if visual.state == .on,let url=expected {try await inspect(url);return}
                let prompt=try resource("reader.txt")
                if let home=expected,isHome(home){try await find(home)}
                var changes=0
                while let url=expected, notes.count<48 {
                    for _ in 0..<300 {
                        try Task.checkCancellation()
                        if browser.ready && browser.view.url==url {break}
                        try await Task.sleep(for:.milliseconds(100))
                    }
                    let page=try await settled(url)
                    let body=String(page.blocks.filter{!Policy.sensitive($0)}.joined(separator:"\n").prefix(2800))
                    guard !body.isEmpty else {throw Problem("Empty document.")}
                    var links=[[String:Any]](), destinations=[URL]()
                    let deny=try resource("restricted.txt")
                    for link in page.links {
                        guard let next=URL(string:link.href),WebDesk.site(next)==WebDesk.site(url),
                              next != url,!visited.contains(next),try allowed(next),!Policy.sensitive(link.name),
                              link.name.lowercased().range(of:deny,options:.regularExpression)==nil else {continue}
                        if url==resultsURL,let filter=search?.include,!filter.isEmpty,
                           !(link.name+" "+next.path).localizedCaseInsensitiveContains(filter){continue}
                        destinations.append(next)
                        links.append(["id":destinations.count,"name":link.name,"path":next.path])
                    }
                    var content:[String:Any]=["goal":request,"notes":notes,"title":page.title,"path":url.path,"excerpt":body,"links":links]
                    if let search {
                        content["search"]=["query":search.query,"include":search.include]
                        if url==resultsURL {
                            guard !links.isEmpty else {throw Problem("No matching documents. Try a broader title filter.")}
                            content["excerpt"]="Filtered search results. Open a matching article."
                            content["matchCount"]=links.count
                        }
                    }
                    let data=try JSONSerialization.data(withJSONObject:content)
                    status.string="Reading \(notes.count+1) · \(url.path)\n\(notes.last ?? "")"
                    let query=try PlannerAPI.request(content:String(decoding:data,as:UTF8.self),image:nil,instructions:prompt,provider:provider)
                    let reply=try await PlannerAPI.send(query,responses:provider.responses)
                    let fresh=try await snapshot(url)
                    guard fresh.title==page.title,fresh.blocks==page.blocks else {
                        guard changes<2 else {throw Problem("Document kept changing.")}
                        changes+=1
                        continue // discard stale model output before any dispatch
                    }
                    changes=0
                    let choice=try JSONDecoder().decode(Decision.self,from:PlannerAPI.output(reply,responses:provider.responses))
                    guard !choice.summary.isEmpty,choice.summary.count<=2400 else {throw Problem("Invalid reading result.")}
                    if ["done","blocked"].contains(choice.operation) {
                        status.string="\(choice.operation) · \(notes.count+1) · \(url.path)\n\(choice.summary)\n\n"+notes.joined(separator:"\n")
                        if choice.operation=="done",url==resultsURL {throw Problem("Search result not inspected.")}
                        if choice.operation=="done",draft.state == .on { try openDraft(choice.summary) }
                        status.scrollToBeginningOfDocument(nil)
                        reset();return
                    }
                    guard choice.operation=="visit",let id=choice.target, id>0,id<=destinations.count,
                          choice.summary.count<=300,notes.count<47 else {throw Problem("Missing link or reached 48 pages.")}
                    let next=destinations[id-1]
                    guard fresh.links.contains(where:{$0.href==next.absoluteString && $0.name==links[id-1]["name"] as? String})
                    else {throw Problem("Document or link changed.")}
                    notes.append(url.path+" · "+(url==resultsURL ? "\(links.count) matches · " : "")+choice.summary)
                    visited.insert(url);expected=next
                    status.string="Opening \(next.path)"
                    browser.view.load(URLRequest(url:next))
                }
            } catch {
                if generation==ticket {status.string=error.localizedDescription;reset()}
            }
        }
    }
}
