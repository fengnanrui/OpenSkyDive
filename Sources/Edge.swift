import AppKit
import ApplicationServices

/// Derived from the live accessibility tree. Never deserialized from provider data.
enum EdgeKind: Equatable {
    case text, tab, sort, pagination, detail, link, search, disclosure, canvas, other

    static func embedded(_ request:String) -> Bool {
        request.range(of:#"(?i)iframe|embedded (?:page|frame|widget)|嵌入(?:式)?(?:网页|页面|框架|窗口|组件|内容)|跨域框架|子框架"#,options:.regularExpression) != nil
    }

    static func visual(_ request:String) -> Bool {
        request.range(of:#"(?i)canvas|画布|自绘|柱状图|条形图|折线图|饼图|图表|bar chart|line chart|pie chart"#,options:.regularExpression) != nil
    }

    static func current(_ request:String) -> Bool {
        guard !request.localizedCaseInsensitiveContains("://") else {return false}
        if let local=ScreenCommand.read(request) {
            if case .mark=local {return embedded(request) || visual(request)}
            return false
        }
        // Resolve the surface only. Individual tasks and their order are planned
        // from the page, including previously unseen controls and labels.
        let context = #"(?i)(?:当前|这个|这张|这一个|此|本|现在的)\s*(?:edge\s*)?(?:网页|页面|标签页?|页|表格|网站|列表)|(?:this|current|active)\s+(?:edge\s+)?(?:tab|page|website|table|list)\b"#
        if request.range(of:context,options:.regularExpression) != nil { return true }
        guard !DirectOpen.mentionsWebTask(request) else { return false }
        if embedded(request) || visual(request) {return true}
        let surface = #"(?i)(?:网页|页面|表格|列表|搜索框|标签页|(?:在|用)\s*(?:microsoft\s+)?edge(?:里|中|上)|\b(?:on the page|in the table|in (?:microsoft )?edge|on this site)\b)"#
        return request.range(of:surface,options:.regularExpression) != nil
    }

    static func address(_ command:String) -> URL? {
        let task = command.replacingOccurrences(of:#"(?i)^(?:请|请帮我|帮我)?(?:在|用|使用|打开|open\s+|use\s+)?\s*(?:microsoft\s+)?edge(?:浏览器)?(?:中|里|\s+to\s+)?[，, ]*"#,with:"",options:.regularExpression)
        return PublicWebTask.start(task)
    }

    static func requested(_ pattern:String,in request:String)->Bool {
        let deny = #"(?:不(?:要|用|必|许|能|再)?|别|禁止|无需|不要再|never |without |avoid |do not |don't |no )[^,，。.!！\n]{0,18}"#
        return request.range(of:"(?i)(?:"+pattern+")",options:.regularExpression) != nil &&
            request.range(of:"(?i)"+deny+"(?:"+pattern+")",options:.regularExpression)==nil
    }

    static func permits(_ review:Review, request:String) -> Bool {
        let item = review.item, p = review.proposal
        if p.operation == .hover {
            return review.risk == .regular && review.scene.controls.contains{$0.edge == .canvas} &&
                requested(#"\bhover(?:ing)?\b|\btooltip\b|悬停|悬浮|移到|移上|提示框"#,in:request)
        }
        guard review.risk == .regular, let kind = item.edge else { return false }
        if p.operation == .reveal { return item.reveal == true }
        if kind == .search {
            guard p.operation == .replace, item.value.isEmpty, let query = p.text, !query.isEmpty,
                  query.utf8.count <= 160, !query.contains("\n") else { return false }
            return request.localizedCaseInsensitiveContains(query)
        }
        return p.operation == .press && [.tab,.sort,.pagination,.detail,.link,.disclosure].contains(kind)
    }
}

/// One task owns one Edge window and the selected browser tab. Toolbar, sibling
/// tab contents, cookies and page scripts are never inputs. When explicitly
/// requested a single embedded document replaces the outer document.
actor EdgeTab {
    static let bundle = "com.microsoft.edgemac"
    struct Observation {
        let scene:SceneState
        let origin:String
        let sites:Set<String>
        let verified:Bool
    }
    private struct Page {
        let window:AXUIElement
        let tab:AXUIElement
        let area:AXUIElement
        let url:URL
        let origin:String
        let outer:AXUIElement
        let outerURL:URL
        let parent:String
        var scope:String { CFEqual(outer,area) ? origin : parent+" → "+origin }
    }
    private struct Node {
        let element:AXUIElement
        let item:Control
        let href:URL?
        let dom:String
    }
    private struct Snapshot {
        let page:Page
        let scene:SceneState
        let nodes:[Int:Node]
    }
    private let target:Target
    private let startingURL:URL?
    private let request:String
    private var snapshot:Snapshot?
    private var nextID = 1
    private let changed = Problem("Edge tab or page changed. Start again in the intended tab.")
    private let emptyPage = Problem("No readable Edge controls. Check Accessibility or let the page finish loading.")
    private let missingFrame = Problem("Bring one embedded page into view, or name its exact host.")
    private let privatePage = Problem("Pause for sign-in. Complete it yourself in Edge, then start a new request.")
    init(_ target:Target, startingURL:URL? = nil, request:String = "") {
        self.target = target
        self.startingURL = startingURL
        self.request=request
    }

    private func get(_ n:AXUIElement,_ key:String) -> CFTypeRef? {
        var v:CFTypeRef?
        guard AXUIElementCopyAttributeValue(n,key as CFString,&v) == .success else { return nil }
        return v
    }
    private func text(_ n:AXUIElement,_ key:String) -> String { get(n,key) as? String ?? "" }
    private func children(_ n:AXUIElement) -> [AXUIElement] { get(n,kAXChildrenAttribute) as? [AXUIElement] ?? [] }
    private func frame(_ n:AXUIElement) -> CGRect? {
        guard let p=get(n,kAXPositionAttribute),let s=get(n,kAXSizeAttribute),
              CFGetTypeID(p)==AXValueGetTypeID(),CFGetTypeID(s)==AXValueGetTypeID() else {return nil}
        var point=CGPoint.zero, size=CGSize.zero
        guard AXValueGetValue(p as! AXValue,.cgPoint,&point), AXValueGetValue(s as! AXValue,.cgSize,&size),
              point.x.isFinite,point.y.isFinite,size.width.isFinite,size.height.isFinite else {return nil}
        return CGRect(origin:point,size:size)
    }
    private func owns(_ item:AXUIElement) -> Bool {
        var owner:pid_t=0
        return AXUIElementGetPid(item,&owner) == .success && owner==target.id
    }

    private func process() throws -> AXUIElement {
        try Task.checkCancellation()
        guard Access.granted,let app=NSRunningApplication(processIdentifier:target.id),
              app.launchDate==target.launched,app.bundleIdentifier==Self.bundle,!app.isTerminated,
              app.isActive || NSWorkspace.shared.frontmostApplication?.processIdentifier==ProcessInfo.processInfo.processIdentifier
        else { throw changed }
        let process=AXUIElementCreateApplication(target.id)
        AXUIElementSetMessagingTimeout(process,0.25)
        return process
    }

    // Query only structural attributes outside the document. Even the title of
    // a different tab is private. AXTabButton within AXWebArea is a page widget.
    private struct Loading:Error {}
    private func page(navigatingTo destination:URL? = nil) throws -> Page {
        let process=try process()
        guard let value=get(process,kAXFocusedWindowAttribute),CFGetTypeID(value)==AXUIElementGetTypeID() else {throw changed}
        let window=value as! AXUIElement
        guard owns(window), let url=URL(string:text(window,kAXDocumentAttribute)),
              let origin=site(url) else { throw changed }
        if let old=snapshot?.page {
            guard CFEqual(window,old.window),origin==old.parent else {throw changed}
        } else if let startingURL {
            guard url == startingURL || url.absoluteString == startingURL.absoluteString + "/" else {throw changed}
        }
        var stack=[window], tab:AXUIElement?, area:AXUIElement?
        for _ in 0..<500 {
            guard let node=stack.popLast() else {break}
            try Task.checkCancellation()
            let role=text(node,kAXRoleAttribute)
            if role=="AXWebArea" {
                if get(node,kAXURLAttribute) as? URL == url {
                    guard area==nil else {throw changed}
                    area=node
                }
                continue
            }
            if role=="AXRadioButton",text(node,kAXSubroleAttribute)=="AXTabButton",get(node,kAXSelectedAttribute) as? Bool==true {
                guard tab==nil else {throw changed}
                tab=node
            }
            if role != "AXToolbar" && role != "AXMenu" {stack.append(contentsOf:children(node).reversed())}
        }
        guard let tab,owns(tab),snapshot.map({ CFEqual($0.page.tab,tab) }) ?? true else {throw changed}
        if area==nil,let destination,url==destination {throw Loading()}
        guard let area,owns(area) else {throw changed}
        if EdgeKind.embedded(request) {
            if let old=snapshot?.page {
                guard CFEqual(old.outer,area),old.outerURL==url else {throw changed}
            }
            let child=try embeddedArea(in:area)
            if let old=snapshot?.page {
                guard CFEqual(old.area,child.0),old.origin==child.2 else {throw changed}
            }
            return Page(window:window,tab:tab,area:child.0,url:child.1,origin:child.2,outer:area,outerURL:url,parent:origin)
        }
        return Page(window:window,tab:tab,area:area,url:url,origin:origin,outer:area,outerURL:url,parent:origin)
    }

    private func site(_ url:URL)->String? {
        guard let origin=WebDesk.site(url),!Policy.sensitive(origin) else {return nil}
        #if OPENSKYDIVE_FIXTURE
        if url.scheme=="http" && ["localhost","127.0.0.1"].contains(url.host) {return origin}
        #endif
        return url.scheme=="https" && url.port==nil ? origin : nil
    }

    // Read structural attributes only until one direct visible frame has
    // been selected. A frame's own URL, never its label, proves its origin.
    private func embeddedArea(in root:AXUIElement) throws -> (AXUIElement,URL,String) {
        guard let viewport=frame(root) else {throw changed}
        var stack=children(root), matches=[(AXUIElement,URL,String)]()
        let keys=["AXRole","AXChildren","AXHidden","AXProtectedContent","AXSubrole"] as CFArray
        let deadline=ContinuousClock.now.advanced(by:.seconds(5))
        for _ in 0..<4000 {
            try Task.checkCancellation()
            guard let n=stack.popLast() else {break}
            var result:CFArray?
            guard ContinuousClock.now<deadline,owns(n),
                  AXUIElementCopyMultipleAttributeValues(n,keys,[],&result) == .success,
                  let a=result as? [Any],a.count==5 else {throw changed}
            let role=a[0] as? String ?? ""
            if a[2] as? Bool==true || role=="AXColumn" {continue}
            if a[3] as? Bool==true || ControlPolicy.protected(role:role,subrole:a[4] as? String ?? "") {throw privatePage}
            if role=="AXWebArea" {
                guard let rect=frame(n),rect.intersection(viewport).width>=24,rect.intersection(viewport).height>=24,
                      let url=get(n,kAXURLAttribute) as? URL,let origin=site(url) else {continue}
                matches.append((n,url,origin))
            } else if let kids=a[1] as? [AXUIElement] {stack.append(contentsOf:kids)}
        }
        guard stack.isEmpty else {throw Problem("Too many embedded documents to verify.")}
        let candidates=Self.matchingHosts(matches.map{$0.1.host ?? ""},request:request).map{matches[$0]}
        if matches.isEmpty {throw missingFrame}
        guard candidates.count==1,let found=candidates.first else {throw Problem("Choose one visible embedded page by its exact host.")}
        return found
    }
    nonisolated static func matchingHosts(_ hosts:[String],request:String)->[Int] {
        let tokens=request.lowercased().split { !"abcdefghijklmnopqrstuvwxyz0123456789.-".contains($0) }
            .map{ $0.trimmingCharacters(in:CharacterSet(charactersIn:".")) }
        let names=tokens.filter{ $0.contains(".") }
        return hosts.indices.filter{ names.isEmpty || names.contains(hosts[$0].lowercased()) }
    }
    private func same(_ a:Page,_ b:Page)->Bool {
        a.url==b.url && a.outerURL==b.outerURL && CFEqual(a.outer,b.outer) &&
        CFEqual(a.window,b.window) && CFEqual(a.tab,b.tab) && CFEqual(a.area,b.area)
    }
    func check() throws {
        guard let old=snapshot,try same(old.page,page()) else { throw changed }
    }

    private struct Context {
        var main=false, form=false, pagination=false, tabs=false
        var heading:AXUIElement?
    }
    private static let keys = ["AXRole","AXSubrole","AXTitle","AXDescription","AXDOMIdentifier","AXEnabled","AXSelected",
                               "AXExpanded","AXURL","AXChildren","AXPlaceholderValue","AXProtectedContent","AXHidden"] as CFArray

    private func read(_ current:Page) throws -> Snapshot {
        let deadline=ContinuousClock.now.advanced(by:.seconds(8))
        let previous=snapshot
        var entries=[(Control,Int)](), nodes=[Int:Node]()
        let chart=EdgeKind.visual(request)
        var canvases=[AXUIElement]()
        var count=0, partial=false
        let viewport=frame(current.area).map { $0.intersection(frame(current.outer) ?? $0) }
        func clean(_ value:String) -> String {
            value.split(whereSeparator:\.isWhitespace).joined(separator:" ")
        }
        func add(_ n:AXUIElement,_ kind:EdgeKind,_ label:String,_ value:String,_ context:Context,
                 href:URL?=nil,dom:String="",enabled:Bool=true) {
            guard !label.isEmpty,!Policy.sensitive(label+" "+value),!label.unicodeScalars.contains(where:{$0.properties.isBidiControl}) else{return}
            let isText=kind == .text
            if !isText && nodes.values.contains(where:{CFEqual($0.element,n)}) {return}
            let old=previous?.nodes.values.first(where:{ CFEqual($0.element,n) && $0.item.edge == kind })
            let id=old?.item.id ?? nextID
            if old==nil {nextID+=1}
            guard nodes[id]==nil else{return}
            let rect=isText ? nil : frame(n)
            let hidden=rect.map{ r in r.height<2 || r.width<2 || !(viewport?.intersects(r) ?? true) } ?? false
            let action = !isText && enabled && rect != nil && label.count<=320 && value.count<=320
            let item=Control(id:id,role:"Edge "+String(describing:kind),label:String(label.prefix(320)),value:String(value.prefix(320)),
                             press:action && kind != .search,replace:action && kind == .search,
                             frame:rect,reveal:action ? hidden : nil,identity:old?.item.identity ?? UUID(),edge:kind)
            nodes[id]=Node(element:n,item:item,href:href,dom:dom)
            let rank=context.pagination || [.tab,.search,.sort].contains(kind) ? 0 : context.main ? 1 : 2
            entries.append((item,rank))
        }
        func walk(_ n:AXUIElement,_ context:Context,_ depth:Int,_ row:inout [String]?,_ root:Bool=false) throws {
            try Task.checkCancellation()
            guard count<1800,depth<40,ContinuousClock.now<deadline else {partial=true;return}
            count+=1
            var result:CFArray?
            guard owns(n),AXUIElementCopyMultipleAttributeValues(n,Self.keys,AXCopyMultipleAttributeOptions(rawValue:0),&result) == .success,
                  let a=result as? [Any],a.count==13 else {partial=true;return}
            let role=a[0] as? String ?? "",sub=a[1] as? String ?? ""
            if !root && role=="AXWebArea" {partial=true;return}
            guard a[12] as? Bool != true,role != "AXColumn",role != "AXToolbar",
                  sub != "AXLandmarkContentInfo",sub != "AXLandmarkBanner" else {return}
            if ControlPolicy.protected(role:role,subrole:sub) || a[11] as? Bool == true {throw privatePage}
            let name=clean([a[2],a[3],a[10]].compactMap{$0 as? String}.first(where:{!$0.isEmpty}) ?? "")
            let dom=a[4] as? String ?? ""
            let enabled=a[5] as? Bool==true
            let href=a[8] as? URL
            var ctx=context
            if sub=="AXLandmarkMain" {ctx.main=true}
            if sub=="AXLandmarkForm" {ctx.form=true}
            if chart && ["AXImage","AXCanvas"].contains(role), !ctx.form,
               let rect=frame(n),rect.width>=160,rect.height>=96,viewport?.contains(rect)==true {
                canvases.append(n)
            }
            if sub=="AXLandmarkNavigation" {
                ctx.pagination = name.range(of:"(?i)pagination|pages|分页",options:.regularExpression) != nil
            }
            if role=="AXTabGroup" {ctx.tabs=true}
            if role=="AXCell" {
                // Chromium lists each column header a second time outside its row.
                guard row != nil else {return}
                ctx.heading=n
            }
            if role=="AXTextField" || role=="AXComboBox" || role=="AXTextArea" {
                if (name+" "+dom).range(of:#"(?i)pass(word|code)|user.?name|one.time|verification|验证码|密码|用户名|信用卡|credit.?card"#,options:.regularExpression) != nil {throw privatePage}
                guard role=="AXTextField",sub=="AXSearchField",enabled,let value=get(n,kAXValueAttribute) as? String,
                      value.utf8.count<=160 else {return}
                add(n,.search,name.isEmpty ? "Search" : name,value,ctx,dom:dom)
                return
            }
            if role=="AXStaticText" {
                let value=clean(text(n,kAXValueAttribute))
                guard !value.isEmpty,!ctx.form,!Policy.sensitive(value) else {return}
                if row != nil {row?.append(value)}
                else {add(n,.text,value,"",ctx)}
                return
            }
            if role=="AXHeading" && !name.isEmpty { add(n,.text,name,"",ctx) }
            if ["AXLink","AXRadioButton","AXButton","AXDisclosureTriangle"].contains(role) {
                guard !name.isEmpty else{return}
                var kind=EdgeKind.other, state=""
                if !ctx.form {
                    if sub=="AXTabButton" && ctx.tabs {kind = .tab; state=(a[6] as? Bool==true) ? "Selected" : "Inactive"}
                    else if let cell=ctx.heading, role=="AXButton",
                            name.range(of:"(?i)sort|排序",options:.regularExpression) != nil {
                        kind = .sort; state=text(cell,"AXSortDirection")
                    } else if ctx.pagination && name.range(of:#"(?i)^(?:next|previous|first|last|下一页|上一页|\d{1,4})$"#,options:.regularExpression) != nil && href==nil {
                        kind = .pagination
                        if ["page","true"].contains(text(n,"AXARIACurrent")) { state="Selected" }
                    } else if role=="AXDisclosureTriangle" {kind = .disclosure;state=(a[7] as? Bool==true) ? "Expanded" : "Collapsed"}
                    else if role=="AXButton",href==nil,
                            name.range(of:#"(?i)^(?:(?:view|show|see|open) details(?: for .+)?|back to (?:products|list|results)|查看详情|返回列表)$"#,options:.regularExpression) != nil {
                        kind = .detail
                    } else if role=="AXLink",let href,WebDesk.site(href)==current.origin,href != current.url,
                              PublicWebTask.destination(href.absoluteString) != nil {
                        kind = .link;state=href.path
                    }
                }
                if let href,WebDesk.site(href) != current.origin {return}
                if kind == .detail && entries.last?.0.label == name {return}
                add(n,kind,name,state,ctx,href:href,dom:dom,enabled:enabled && state != "Selected")
                return
            }
            var tableRow:[String]? = role=="AXRow" ? [] : nil
            let children=a[9] as? [AXUIElement] ?? []
            for child in children.prefix(400) {
                if role=="AXRow" {try walk(child,ctx,depth+1,&tableRow)}
                else { try walk(child,ctx,depth+1,&row) }
            }
            if children.count>400 {partial=true}
            if let tableRow,!tableRow.isEmpty {add(n,.text,tableRow.joined(separator:" | "),"",ctx)}
        }
        var row:[String]?
        try walk(current.area,Context(),0,&row,true)
        guard try same(current,page()) else {throw changed}
        if chart {
            guard canvases.count==1,let canvas=canvases.first,let rect=frame(canvas) else {
                throw Problem("Show one complete chart in Edge and try again.")
            }
            if let old=previous?.nodes[1] {
                guard CFEqual(old.element,canvas),old.item.frame==rect else {throw changed}
            }
            let control=Control(id:1,role:"Edge canvas",label:"Visible chart",value:"",press:false,replace:false,
                                frame:rect,identity:previous?.nodes[1]?.item.identity ?? UUID(),edge:.canvas)
            return Snapshot(page:current,scene:SceneState(app:"Microsoft Edge",window:current.scope,controls:[control],truncated:false),
                            nodes:[1:Node(element:canvas,item:control,href:nil,dom:"")])
        }
        var keep=Set<Int>(), bytes=0
        for priority in 0...2 {
            for (item,rank) in entries where rank==priority {
                let length=item.label.utf8.count+item.value.utf8.count+80
                guard keep.count<125,bytes+length<=24000 else{partial=true;continue}
                keep.insert(item.id);bytes+=length
            }
        }
        let controls=entries.map(\.0).filter{keep.contains($0.id)}
        guard !controls.isEmpty else {throw emptyPage}
        return Snapshot(page:current,scene:SceneState(app:"Microsoft Edge",window:current.scope,controls:controls,truncated:partial),
                        nodes:nodes.filter{keep.contains($0.key)})
    }

    private func verified(_ last:Review, old:Snapshot, new:Snapshot) -> Bool {
        let item=last.item
        if last.proposal.operation != .press {return ResultCheck.verified(last,after:new.scene)}
        let after=new.nodes[item.id]?.item
        let changedRows=old.scene.controls.filter{$0.edge == .text}.map(\.label) != new.scene.controls.filter{$0.edge == .text}.map(\.label)
        switch item.edge {
        case .tab: return after?.value=="Selected" && item.value=="Inactive"
        case .sort: return after != nil && item.value != after?.value && changedRows
        case .pagination:
            let before=old.scene.controls.first{$0.edge == .pagination && $0.value=="Selected"}
            guard let selected=new.scene.controls.first(where:{$0.edge == .pagination && $0.value=="Selected"}),
                  before?.label != selected.label,changedRows else {return false}
            return Int(item.label)==nil || selected.label==item.label
        case .disclosure: return after != nil && item.value != after?.value
        case .link: return old.nodes[item.id]?.href == new.page.url && new.page.url != old.page.url
        case .detail: return changedRows && (new.page.url != old.page.url || after==nil)
        default: return false
        }
    }

    func observe(after last:Review?) async throws -> Observation {
        let old=snapshot
        if snapshot==nil {
            // Chromium exposes its renderer on demand. This is a request to
            // the target process only. Verify availability by reading the tree.
            let app=try process()
            _=AXUIElementSetAttributeValue(app,"AXEnhancedUserInterface" as CFString,kCFBooleanTrue)
            // A cross-origin renderer can arrive several seconds after the
            // top document. Do not retry a login prompt or ambiguous target.
            let deadline=ContinuousClock.now.advanced(by:.seconds(startingURL==nil && !EdgeKind.embedded(request) ? 4 : 14))
            while ContinuousClock.now<deadline {
                do { _=try page(); break }
                catch let e as Problem where e==missingFrame || e==changed {
                    try await Task.sleep(for:.milliseconds(200))
                }
            }
        }
        let navigating=last?.item.edge == .link && last?.proposal.operation == .press
        let attempts=navigating ? 10 : (last?.proposal.operation.pointer==true ? 1:4)
        var stable:[String]?
        for attempt in 0..<attempts {
            if attempt>0 { try await Task.sleep(for:.milliseconds(300)) }
            let current:Page
            let destination=navigating ? last.flatMap{old?.nodes[$0.item.id]?.href} : nil
            do {current=try page(navigatingTo:destination)}
            catch is Loading {
                guard attempt<attempts-1 else {throw changed}
                stable=nil
                continue
            }
            if let old,!same(old.page,current) {
                guard let last,last.proposal.operation == .press,
                      last.item.edge == .detail || (last.item.edge == .link && old.nodes[last.item.id]?.href==current.url) else {throw changed}
            }
            let fresh:Snapshot
            do { fresh=try read(current) }
            catch let e as Problem where navigating && (e==changed || e==emptyPage) && attempt<attempts-1 {
                guard try page().url==destination else {throw changed}
                stable=nil
                continue
            }
            var success=old.flatMap{ before in last.map{verified($0,old:before,new:fresh)} } ?? false
            if navigating,success,let old {
                // Single-page applications often commit the address before
                // replacing the previous list. Wait for changed, stable content.
                func content(_ view:Snapshot)->[String] {view.scene.controls.map(\.label)}
                let rows=content(fresh)
                success = rows != content(old) && rows==stable && get(current.area,"AXElementBusy") as? Bool != true
                stable=rows
            }
            if last==nil || success || attempt==attempts-1 {
                snapshot=fresh
                return Observation(scene:fresh.scene,origin:current.scope,sites:[current.origin,current.parent],verified:success)
            }
        }
        throw changed
    }

    private func hit(_ point:CGPoint,canvas:AXUIElement,system:Bool=false) throws {
        let app=system ? AXUIElementCreateSystemWide() : try process()
        var hit:AXUIElement?
        guard AXUIElementCopyElementAtPosition(app,Float(point.x),Float(point.y),&hit) == .success,
              let hit,owns(hit),CFEqual(hit,canvas) else {throw Problem("The Edge chart is obscured or changed.")}
    }

    func picture() async throws -> VisualFrame {
        guard let old=snapshot,let n=old.nodes[1],n.item.edge == .canvas,
              let window=frame(old.page.window),let rect=n.item.frame,rect==frame(n.element) else {throw changed}
        try check()
        func validate() throws {
            guard frame(old.page.window)==window,frame(n.element)==rect else{throw changed}
            for x in [0.05,0.5,0.95] {for y in [0.05,0.5,0.95] {
                try hit(CGPoint(x:rect.minX+rect.width*x,y:rect.minY+rect.height*y),canvas:n.element)
            }}
        }
        try validate()
        let image=try await WindowVision.crop(pid:target.id,window:window,region:rect.insetBy(dx:1,dy:1))
        try check()
        try validate()
        return image
    }

    func gesture(_ review:Review,picture original:VisualFrame,activity:DesktopActivity?) async throws {
        guard let old=snapshot,old.scene==review.scene,let n=old.nodes[1],n.item.edge == .canvas,
              try review.proposal.validate(in:old.scene,image:original)==review.item,
              try Policy.check(review.proposal,review.item,in:old.scene)==review.risk else {throw changed}
        let path=try PointerPath(review.proposal,frame:original)
        try path.recheck(original,try await picture())
        guard activity?.changed != true else {throw EdgeInterruption()}
        func test(_ point:CGPoint)throws {
            try Task.checkCancellation()
            guard frame(n.element)==n.item.frame,
                  get(old.page.tab,kAXSelectedAttribute) as? Bool==true,
                  text(old.page.window,kAXDocumentAttribute)==old.page.outerURL.absoluteString,
                  get(old.page.area,kAXURLAttribute) as? URL==old.page.url else {throw changed}
            try hit(point,canvas:n.element,system:true)
        }
        try test(path.points[0])
        try await path.position()
        try check()
        try test(path.points[0])
        guard activity?.receivedInput != true else {throw EdgeInterruption()}
        if review.proposal.operation == .hover {try path.requirePosition();return}
        try path.recheck(original,try await picture())
        guard activity?.receivedInput != true else {throw EdgeInterruption()}
        try await path.send(review.proposal.operation,check:test)
    }

    func apply(_ review:Review, activity:DesktopActivity?) throws {
        guard let old=snapshot,old.scene==review.scene,let original=old.nodes[review.item.id],
              try review.proposal.validate(in:old.scene)==review.item,
              try Policy.check(review.proposal,review.item,in:old.scene)==review.risk else {throw changed}
        try check()
        let fresh=try read(old.page)
        guard let node=fresh.nodes[original.item.id],CFEqual(node.element,original.element),
              node.href==original.href,node.dom==original.dom,node.item==original.item else {throw changed}
        if original.item.edge == .sort || original.item.edge == .pagination || original.item.edge == .detail {
            // A reactive list may reuse its button while replacing the row.
            guard fresh.scene.controls.filter({$0.edge == .text}).map(\.label) ==
                  old.scene.controls.filter({$0.edge == .text}).map(\.label) else {throw changed}
        }
        try Task.checkCancellation()
        guard activity?.changed != true else {throw EdgeInterruption()}
        let status:AXError
        switch review.proposal.operation {
        case .reveal: status=AXUIElementPerformAction(node.element,"AXScrollToVisible" as CFString)
        case .press: status=AXUIElementPerformAction(node.element,kAXPressAction as CFString)
        case .replace,.append:
            guard node.item.edge == .search,let value=review.proposal.finalValue(for:node.item),
                  get(node.element,kAXValueAttribute) as? String == node.item.value else {throw changed}
            status=AXUIElementSetAttributeValue(node.element,kAXValueAttribute as CFString,value as CFString)
        default:throw changed
        }
        guard status == .success else {throw Problem("Edge did not accept the action. Check the page before retrying.")}
    }
}

struct EdgeInterruption: Error {}
