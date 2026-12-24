import AppKit
import ApplicationServices

/// Derived from the live accessibility tree. Never deserialized from provider data.
enum EdgeKind: Equatable {
    case text, tab, sort, pagination, detail, link, search, disclosure, other

    static func current(_ request:String) -> Bool {
        guard !request.localizedCaseInsensitiveContains("://"), ScreenCommand.read(request) == nil else { return false }
        // Resolve the surface only. Individual tasks and their order are planned
        // from the page, including previously unseen controls and labels.
        let context = #"(?i)(?:当前|这个|这张|这一个|此|本|现在的)\s*(?:edge\s*)?(?:网页|页面|标签页?|页|表格|网站|列表)|(?:this|current|active)\s+(?:edge\s+)?(?:tab|page|website|table|list)\b"#
        if request.range(of:context,options:.regularExpression) != nil { return true }
        guard !DirectOpen.mentionsWebTask(request) else { return false }
        let surface = #"(?i)(?:网页|页面|表格|列表|搜索框|标签页|(?:在|用)\s*(?:microsoft\s+)?edge(?:里|中|上)|\b(?:on the page|in the table|in (?:microsoft )?edge|on this site)\b)"#
        return request.range(of:surface,options:.regularExpression) != nil
    }

    static func address(_ command:String) -> URL? {
        let task = command.replacingOccurrences(of:#"(?i)^(?:请|请帮我|帮我)?(?:在|用|使用|打开|open\s+|use\s+)?\s*(?:microsoft\s+)?edge(?:浏览器)?(?:中|里|\s+to\s+)?[，, ]*"#,with:"",options:.regularExpression)
        return PublicWebTask.start(task)
    }

    static func permits(_ review:Review, request:String) -> Bool {
        let item = review.item, p = review.proposal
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
/// tab contents, cross-origin frames, cookies and page scripts are never inputs.
actor EdgeTab {
    static let bundle = "com.microsoft.edgemac"
    struct Observation {
        let scene:SceneState
        let origin:String
        let verified:Bool
    }
    private struct Page {
        let window:AXUIElement
        let tab:AXUIElement
        let area:AXUIElement
        let url:URL
        let origin:String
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
    private var snapshot:Snapshot?
    private var nextID = 1
    private let changed = Problem("Edge tab or page changed. Start again in the intended tab.")
    private let privatePage = Problem("Pause for sign-in. Complete it yourself in Edge, then start a new request.")
    init(_ target:Target, startingURL:URL? = nil) {
        self.target = target
        self.startingURL = startingURL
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
    private func page() throws -> Page {
        let process=try process()
        guard let value=get(process,kAXFocusedWindowAttribute),CFGetTypeID(value)==AXUIElementGetTypeID() else {throw changed}
        let window=value as! AXUIElement
        guard owns(window), let url=URL(string:text(window,kAXDocumentAttribute)),
              let origin=WebDesk.site(url), url.scheme=="https",url.port==nil,
              !Policy.sensitive(origin) else { throw changed }
        if let old=snapshot?.page {
            guard CFEqual(window,old.window),origin==old.origin else {throw changed}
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
        guard let tab,let area,owns(tab),owns(area),snapshot.map({ CFEqual($0.page.tab,tab) }) ?? true else {throw changed}
        return Page(window:window,tab:tab,area:area,url:url,origin:origin)
    }
    private func same(_ a:Page,_ b:Page)->Bool {
        a.url==b.url && CFEqual(a.window,b.window) && CFEqual(a.tab,b.tab) && CFEqual(a.area,b.area)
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
        var count=0, partial=false
        let viewport=frame(current.area)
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
            guard a[12] as? Bool != true,role != "AXColumn",role != "AXToolbar",sub != "AXLandmarkContentInfo" else {return}
            if ControlPolicy.protected(role:role,subrole:sub) || a[11] as? Bool == true {throw privatePage}
            let name=clean([a[2],a[3],a[10]].compactMap{$0 as? String}.first(where:{!$0.isEmpty}) ?? "")
            let dom=a[4] as? String ?? ""
            let enabled=a[5] as? Bool==true
            let href=a[8] as? URL
            var ctx=context
            if sub=="AXLandmarkMain" {ctx.main=true}
            if sub=="AXLandmarkForm" {ctx.form=true}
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
        var keep=Set<Int>(), bytes=0
        for priority in 0...2 {
            for (item,rank) in entries where rank==priority {
                let length=item.label.utf8.count+item.value.utf8.count+80
                guard keep.count<125,bytes+length<=24000 else{partial=true;continue}
                keep.insert(item.id);bytes+=length
            }
        }
        let controls=entries.map(\.0).filter{keep.contains($0.id)}
        guard !controls.isEmpty else {throw Problem("No readable Edge controls. Check Accessibility or let the page finish loading.")}
        return Snapshot(page:current,scene:SceneState(app:"Microsoft Edge",window:current.origin,controls:controls,truncated:partial),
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
            let deadline=ContinuousClock.now.advanced(by:.seconds(startingURL==nil ? 4 : 14))
            while (try? page()) == nil && ContinuousClock.now<deadline {
                try await Task.sleep(for:.milliseconds(200))
            }
        }
        var current=try page()
        for attempt in 0..<4 {
            if let old,!same(old.page,current) {
                guard let last,last.proposal.operation == .press,
                      last.item.edge == .detail || (last.item.edge == .link && old.nodes[last.item.id]?.href==current.url) else {throw changed}
            }
            let fresh=try read(current)
            let success=old.flatMap{ before in last.map{verified($0,old:before,new:fresh)} } ?? false
            if last==nil || success || attempt==3 {
                snapshot=fresh
                return Observation(scene:fresh.scene,origin:current.origin,verified:success)
            }
            try await Task.sleep(for:.milliseconds(300))
            current=try page()
        }
        throw changed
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
