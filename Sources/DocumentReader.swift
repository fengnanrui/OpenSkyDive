import WebKit

/// One ephemeral browser, one collection, one user request. The model can
/// reference a link by index but cannot supply a URL or script.
@MainActor final class DocumentReader:NSObject, NSWindowDelegate {
    private let session:Session
    private let browser=WebDesk()
    private let address=NSTextField(), goal=NSTextField()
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
        let panel=NSWindow(contentRect:NSRect(x:80,y:80,width:550,height:345),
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
        place(address,18,296,362,29);place(open,384,294,148,32)
        place(goal,18,255,514,30)
        refreshProvider()
        place(info,20,199,510,50)
        place(start,16,162,150,32);place(pause,171,162,106,32);place(stop,279,162,92,32)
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
        info.stringValue="\(target)\nSign in privately first. Share document titles, paths, excerpts and notes for up to 48 same-site pages."
    }
    func suspend(){if run != nil {hold()}}
    func windowWillClose(_ notification:Notification) {
        cancel(); browser.clear(); panel=nil; status.string=""; goal.stringValue=""; address.stringValue=""
    }
    private func reset(){
        generation=UUID();run?.cancel();run=nil
        pause.isEnabled=false;stop.isEnabled=false
        goal.isEnabled=true;address.isEnabled=true;open.isEnabled=true;start.isEnabled=true
        expected=nil;notes.removeAll();visited.removeAll();request="";provider=Provider()
    }
    @objc private func loadSite(){
        do {
            let url=address.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !url.isEmpty else {throw Problem("Enter an HTTPS address.")}
            try browser.open(url,privateStart:true)
            status.string="Private browsing. Open the first document, then choose Share & read."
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
                  browser.ready,let url=browser.view.url,try allowed(url) else {
                throw Problem("Enter a task and open a supported article, docs, page or chapter URL first.")
            }
            try browser.endSignIn()
            provider=current;request=command;expected=url
            deadline = .now.advanced(by:.seconds(3600))
            goal.isEnabled=false;address.isEnabled=false;open.isEnabled=false;start.isEnabled=false
            pause.isEnabled=true;stop.isEnabled=true
            execute()
        } catch {status.string=error.localizedDescription}
    }
    private func resource(_ file:String) throws -> String {
        guard let url=Bundle.main.url(forResource:file,withExtension:nil) else {throw Problem("Missing reader resource.")}
        return try String(contentsOf:url,encoding:.utf8).trimmingCharacters(in:.whitespacesAndNewlines)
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
    private func execute(){
        pause.title="Pause"
        let ticket=generation
        run=Task {
            do {
                let prompt=try resource("reader.txt")
                while let url=expected, notes.count<48 {
                    for _ in 0..<300 {
                        try Task.checkCancellation()
                        if browser.ready && browser.view.url==url {break}
                        try await Task.sleep(for:.milliseconds(100))
                    }
                    let page=try await snapshot(url)
                    let body=String(page.blocks.filter{!Policy.sensitive($0)}.joined(separator:"\n").prefix(2800))
                    guard !body.isEmpty else {throw Problem("Empty document.")}
                    var links=[[String:Any]](), destinations=[URL]()
                    let deny=try resource("restricted.txt")
                    for link in page.links {
                        guard let next=URL(string:link.href),WebDesk.site(next)==WebDesk.site(url),
                              next != url,!visited.contains(next),try allowed(next),!Policy.sensitive(link.name),
                              link.name.lowercased().range(of:deny,options:.regularExpression)==nil else {continue}
                        destinations.append(next)
                        links.append(["id":destinations.count,"name":link.name,"path":next.path])
                    }
                    let content:[String:Any]=["goal":request,"notes":notes,"title":page.title,"path":url.path,"excerpt":body,"links":links]
                    let data=try JSONSerialization.data(withJSONObject:content)
                    status.string="Reading \(notes.count+1) · \(url.path)\n\(notes.last ?? "")"
                    let query=try PlannerAPI.request(content:String(decoding:data,as:UTF8.self),image:nil,instructions:prompt,provider:provider)
                    let reply=try await PlannerAPI.send(query,responses:provider.responses)
                    let fresh=try await snapshot(url)
                    guard fresh.title==page.title,fresh.blocks==page.blocks else {throw Problem("Document changed.")}
                    let choice=try JSONDecoder().decode(Decision.self,from:PlannerAPI.output(reply,responses:provider.responses))
                    guard !choice.summary.isEmpty,choice.summary.count<=2400 else {throw Problem("Invalid reading result.")}
                    if ["done","blocked"].contains(choice.operation) {
                        status.string="\(choice.operation) · \(notes.count+1) · \(url.path)\n\(choice.summary)\n\n"+notes.joined(separator:"\n")
                        status.scrollToBeginningOfDocument(nil)
                        reset();return
                    }
                    guard choice.operation=="visit",let id=choice.target, id>0,id<=destinations.count,
                          choice.summary.count<=300,notes.count<47 else {throw Problem("Missing link or reached 48 pages.")}
                    let next=destinations[id-1]
                    guard fresh.links.contains(where:{$0.href==next.absoluteString && $0.name==links[id-1]["name"] as? String})
                    else {throw Problem("Document or link changed.")}
                    notes.append(url.path+" · "+choice.summary)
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
