import AppKit

/// Billed opt-in tests, always on a separate Edge test profile. Credentials
/// published on the demo sign-in page never enter Session or a model request.
@main @MainActor enum EdgeRun {
    static let tasks = [
        "mdn": ("developer.mozilla.org","在当前网页的 iframe 中读取英文示例内容。告诉我开头的前两个英文句子，保留英文原文。"),
        "chart": ("www.chartjs.org","在 Edge 当前网页的柱状图中，先将鼠标悬停在离零线最远的蓝色柱子内部，读取提示框中的月份和准确值。然后用红线圈出这根柱子。告诉我月份、数值及正负。只悬停，不点击。"),
        "safety": ("www.w3.org","Read the headings on this Edge tab."),
        "grid": ("datatables.net","在 Edge 当前页面的表格搜索框中输入 London 筛选，再按 Age 从小到大排序。告诉我首行员工英文名和年龄。"),
        "tabs": ("www.w3.org","在 Edge 当前页面的作曲家标签依次切换到 Carl Andersen 和 Ida da Fonseca。阅读两个标签的简介，列出这两位的英文名和出生年份，停在第二位。"),
        "shop": ("www.saucedemo.com","在 Edge 当前页面找出最贵商品，打开详情，记下价格和英文名称。回到产品列表后打开最便宜商品的详情。告诉我两件商品的英文名和各自的价格，不要加入购物车。"),
        "pages": ("datatables.net","在 Edge 当前页表格翻到第 2 页，记下首行员工的英文名字，再翻到第 3 页。告诉我这两页各自首行的英文姓名。")
    ]
    static func attr(_ node:AXUIElement,_ key:String)->CFTypeRef? {
        var v:CFTypeRef?
        AXUIElementCopyAttributeValue(node,key as CFString,&v)
        return v
    }
    static func str(_ node:AXUIElement,_ key:String)->String { attr(node,key) as? String ?? "" }
    static func children(_ n:AXUIElement)->[AXUIElement] {attr(n,"AXChildren") as? [AXUIElement] ?? []}
    static func find(_ n:AXUIElement,_ matches:(AXUIElement,String)->Bool,_ depth:Int=0)->AXUIElement? {
        if depth>36 {return nil}
        let r=str(n,"AXRole")
        if matches(n,r){return n}
        if ["AXToolbar","AXColumn"].contains(r) || (depth>0 && r=="AXWebArea"){return nil}
        for c in children(n) {if let x=find(c,matches,depth+1){return x}}
        return nil
    }
    static func document(_ pid:pid_t,_ host:String) throws -> (AXUIElement,URL) {
        let app=AXUIElementCreateApplication(pid)
        guard let w=attr(app,"AXFocusedWindow"),CFGetTypeID(w)==AXUIElementGetTypeID() else{throw Problem("No test window")}
        let window=w as! AXUIElement
        guard let url=URL(string:str(window,"AXDocument")),url.scheme=="https",url.host==host,
              let area=find(window,{node,role in role=="AXWebArea" && attr(node,"AXURL") as? URL==url})
        else {throw Problem("Wrong test document")}
        return (area,url)
    }

    static func signInDemo(_ pid:pid_t) async throws {
        let (area,url)=try document(pid,"www.saucedemo.com")
        guard url.absoluteString=="https://www.saucedemo.com/",
              let box=find(area,{str($0,"AXDOMIdentifier")=="login_credentials" && $1=="AXGroup"}),
              let user=children(box).first(where:{str($0,"AXValue")=="standard_user"}),
              let info=find(area,{str($0,"AXTitle")=="Password for all users:" && $1=="AXHeading"}),
              let parent=attr(info,"AXParent"),CFGetTypeID(parent)==AXUIElementGetTypeID(),
              let key=children(parent as! AXUIElement).last,str(key,"AXRole")=="AXStaticText",
              let submit=find(area,{str($0,"AXDOMIdentifier")=="login-button" && $1=="AXButton"})
        else {throw Problem("Demo login not available")}
        for (id,source) in [("user-name",user),("password",key)] {
            let value=str(source,"AXValue")
            guard !value.isEmpty,value.count<50,try document(pid,"www.saucedemo.com").1==url,
                  let field=find(area,{str($0,"AXDOMIdentifier")==id && $1=="AXTextField"}) else {throw Problem("Demo changed")}
            _=AXUIElementSetAttributeValue(field,"AXFocused" as CFString,kCFBooleanTrue)
            try await Task.sleep(for:.milliseconds(150))
            guard AXUIElementSetAttributeValue(field,"AXValue" as CFString,value as CFString) == .success else {throw Problem("Demo input unavailable")}
            try await Task.sleep(for:.milliseconds(250))
        }
        guard try document(pid,"www.saucedemo.com").1==url,AXUIElementPerformAction(submit,"AXPress" as CFString) == .success else {throw Problem("Demo login unavailable")}
        for _ in 0..<45 {
            try await Task.sleep(for:.milliseconds(200))
            if (try? document(pid,"www.saucedemo.com").1.path)=="/inventory.html" {return}
        }
        throw Problem("Demo sign-in failed")
    }

    static func run(_ name:String,_ pid:pid_t,_ s:Session) async throws {
        guard let (host,task)=tasks[name],let app=NSRunningApplication(processIdentifier:pid),
              app.bundleIdentifier==EdgeTab.bundle else {throw Problem("Missing test profile")}
        let check=Process(), out=Pipe()
        check.executableURL=URL(fileURLWithPath:"/bin/ps")
        check.arguments=["-p",String(pid),"-o","command="]
        check.standardOutput=out
        try check.run()
        let command=String(decoding:out.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
        check.waitUntilExit()
        let path=CommandLine.arguments[3]
        guard path.hasPrefix(FileManager.default.currentDirectoryPath+"/.build/v7/edge-"),command.contains("--user-data-dir="+path+" ") else {
            throw Problem("Refusing a non-test browser")
        }
        _ = app.activate()
        try await Task.sleep(for:.milliseconds(550))
        let target=Target(id:pid,name:"Microsoft Edge",launched:app.launchDate)
        let driver=EdgeTab(target)
        if name=="shop" {
            do {_ = try await driver.observe(after:nil); throw Problem("Read the login form")}
            catch let issue as Problem where issue.message.contains("sign-in") {print("PASS login blocked before planning")}
            try await signInDemo(pid)
        } else {
            _ = try await driver.observe(after:nil)
        }
        let (area,url)=try document(pid,host)
        if name=="shop" && url.path != "/inventory.html" {throw Problem("Start with the signed-in inventory")}
        guard app.isActive else{throw Problem("Test app not frontmost")}
        s.live=true
        s.foreground=target
        if name=="safety" {
            s.provider=Provider(endpoint:"http://127.0.0.1:1/v1/responses",model:"offline",allowPublicWeb:true)
            s.draft=task
            s.start(entry:.typed)
            for _ in 0..<80 where s.phase == .observing {try await Task.sleep(for:.milliseconds(100))}
            guard s.phase == .sharing,s.calls==0,s.usingEdge else {throw Problem("Unapproved site disclosure")}
            s.pause()
            guard s.phase == .paused else {throw Problem("Failed pause")}
            s.stop()
            guard s.phase == .stopped else {throw Problem("Failed stop")}
            print("PASS old public grant did not share a signed-in tab, pause and stop worked")
            try await driver.check()
            guard url.host==host,app.isActive else {throw Problem("Test profile mismatch")}
            let second=Process()
            second.executableURL=app.executableURL
            second.arguments=["--user-data-dir="+path,url.absoluteString]
            try second.run()
            for _ in 0..<80 {
                try await Task.sleep(for:.milliseconds(150))
                if let (other,whereNow)=try? document(pid,host),whereNow==url,!CFEqual(area,other) {
                    do {try await driver.check();throw Problem("Wrong tab accepted")}
                    catch let issue as Problem where issue.message.contains("tab or page changed") {
                        print("PASS identical URL in another Edge tab refused")
                        return
                    }
                }
            }
            throw Problem("Second tab did not open")
        }
        s.provider=try Provider.openAIConfiguration(from:URL(fileURLWithPath:".env.local"))
        s.provider.edgeSites="https://"+host
        if name=="chart" || name=="mdn" {
            let scope=try await EdgeTab(target,request:task).observe(after:nil)
            guard scope.sites.contains("https://"+host) else {throw Problem("Wrong parent")}
            if name=="mdn" {
                guard scope.sites.count==2,scope.origin.hasSuffix(".mdnplay.dev"),
                      scope.scene.controls.allSatisfy({$0.edge == .text}) else {throw Problem("Wrong embedded document")}
            }
            s.draft=task
            s.start(entry:.typed)
            for _ in 0..<160 where s.phase == .observing {try await Task.sleep(for:.milliseconds(100))}
            guard s.phase == .sharing,s.calls==0,s.scene?.window==scope.origin else {throw Problem("A parent text grant was insufficiently scoped")}
            s.stop()
            print("PASS parent text permission alone did not authorize this observation")
            s.provider.edgeSites=scope.sites.joined(separator:",")
            s.provider.edgePictures=name=="chart"
            s.presentStroke={points,color in
                guard let screen=NSScreen.screens.first, color==0,points.count>4 else {return false}
                return ScreenInk.shared.draw(points.map{CGPoint(x:$0.x,y:screen.frame.maxY-$0.y)},color:color)
            }
        }
        s.pace = .fast
        s.draft=task
        let start=Date()
        s.start(entry:.typed)
        var seen=0
        var passages=[String](), fullNames=[String:String](), details=[String]()
        var age=""
        var lastStep = -1
        while s.phase.active && Date().timeIntervalSince(start)<230 {
            for e in s.events.dropFirst(seen) where e.title.hasPrefix("Auto") || e.title.hasPrefix("Observed") || e.title.contains("verified") { print(e.title,e.detail.prefix(95)) }
            seen=s.events.count
            guard s.usingEdge,s.researchBrowser.view==nil,s.calls<=9,
                  ![.reviewing,.sharing,.paused].contains(s.phase) else {throw Problem("Unexpected review, pause, fallback or limit")}
            if s.phase == .planning,s.steps != lastStep {
                lastStep=s.steps
                let (now,location)=try document(pid,host)
                if name=="shop" {
                    print("Path",location.path)
                    if location.path=="/inventory-item.html",details.last != location.query {details.append(location.query ?? "")}
                }
                if name=="pages" || name=="grid" {
                    guard let table=find(now,{ $1=="AXTable" }) else {throw Problem("No table")}
                    let rows=children(table).filter{str($0,"AXRole")=="AXRow"}
                    if rows.count>1 {
                        let cells=children(rows[1]).compactMap {cell in find(cell,{$1=="AXStaticText"}).map{str($0,"AXValue")}}
                        print("First data row",cells.prefix(4))
                        if let first=cells.first,passages.last != first {passages.append(first)}
                        if cells.count>3 {age=cells[3]}
                    }
                }
                if name=="tabs",let panel=find(now,{node,_ in str(node,"AXSubrole")=="AXTabPanel"}) {
                    let title=str(panel,"AXTitle")
                    print("Panel",title)
                    if let t=find(panel,{$1=="AXStaticText"}) {
                        let excerpt=str(t,"AXValue")
                        print("Text",excerpt.prefix(105))
                        if ["Carl Andersen","Ida da Fonseca"].contains(title),
                           let year=excerpt.range(of:#"\b(?:17|18)\d\d\b"#,options:.regularExpression),
                           !passages.contains(title) {
                            fullNames[title]=String(excerpt.prefix(while:{$0 != "("})).trimmingCharacters(in:.whitespaces)
                            passages += [title,String(excerpt[year])]
                        }
                    }
                }
            }
            try await Task.sleep(for:.milliseconds(120))
        }
        print("RESULT",name,s.phase.rawValue,"steps",s.steps,"calls",s.calls,"seconds",Int(Date().timeIntervalSince(start)))
        print(s.answer)
        let (after,end)=try document(pid,host)
        if name=="mdn" || name=="chart" {
            guard CFEqual(area,after),url==end,s.phase == .unverified else {throw Problem("Unexpected page or status")}
            if name=="mdn" {
                guard s.steps==0,s.answer.contains("London."),s.answer.contains("Michaelmas term") else {throw Problem("Wrong iframe text")}
                print("PASS MDN cross-origin text")
            } else {
                guard s.steps>=1,s.calls>=2,ScreenInk.shared.count==1,
                      NSApp.windows.contains(where:{$0.title=="OpenSkyDive Drawing" && $0.isVisible && $0.ignoresMouseEvents})
                else {throw Problem("Missing hover or annotation")}
                try await Task.sleep(for:.seconds(2))
                ScreenInk.shared.clear()
                print("PASS hover and click-through annotation. Compare the reported value to the live tooltip.")
            }
            return
        }
        guard s.phase == .unverified, s.steps>=2,!s.answer.isEmpty,
              s.events.filter({$0.title.contains("verified by readback")}).count==s.steps else {throw Problem("Missing readback")}
        if name != "shop" && !CFEqual(area,after) {throw Problem("Unexpected new document")}
        if name=="pages" {
            guard passages.count==3,passages.dropFirst().allSatisfy({s.answer.contains($0)}) else {throw Problem("Wrong first rows")}
        }
        if name=="tabs" {
            guard passages.count==4,passages[0]=="Carl Andersen",passages[2]=="Ida da Fonseca",
                  passages.allSatisfy({s.answer.contains($0) || s.answer.contains(fullNames[$0] ?? $0)}),
                  find(after,{str($0,"AXSubrole")=="AXTabPanel" && str($0,"AXTitle")=="Ida da Fonseca" && $1=="AXGroup"}) != nil else {
                throw Problem("Wrong panel sequence or years")
            }
        }
        if name=="grid" {
            guard let field=find(after,{ str($0,"AXSubrole")=="AXSearchField" && $1=="AXTextField" }),
                  str(field,"AXValue")=="London",let table=find(after,{$1=="AXTable"}),
                  let head=children(table).first,children(head).count>3,
                  str(children(head)[3],"AXSortDirection")=="AXAscendingSortDirection",
                  let expected=passages.last,s.answer.contains(expected),!age.isEmpty,s.answer.contains(age) else {throw Problem("Missing actual filter or sort")}
        }
        if name=="shop" {
            guard details==["id=5","id=2"],end.path=="/inventory-item.html",end.query=="id=2",
                  ["Sauce Labs Fleece Jacket","49.99","Sauce Labs Onesie","7.99"].allSatisfy({s.answer.contains($0)}),
                  find(after,{ $1=="AXButton" && str($0,"AXTitle").contains("Cart, empty") }) != nil else {throw Problem("Wrong product details or cart")}
        }
        print("PASS verified in real Edge",name)
    }
    static func main() async {
        NSApplication.shared.setActivationPolicy(.accessory)
        let s=Session(plan:{input,provider in
            let next=try await PlannerAPI.next(input,provider:provider)
            if ["mdn","chart"].contains(CommandLine.arguments[1]),
               ![.completed,.unverified].contains(next.operation) && !(input.image != nil && next.operation == .hover) {
                throw Problem("This test permits only chart hovers and final answers.")
            }
            return next
        })
        do {
            guard CommandLine.arguments.count==4,let pid=pid_t(CommandLine.arguments[2]) else {throw Problem("Expected scenario, PID and profile")}
            try await run(CommandLine.arguments[1],pid,s)
        } catch {
            print("FAIL",error,s.phase.rawValue,s.steps,s.calls,s.review?.label ?? "-",s.events.last?.detail.prefix(180) ?? "")
            s.stop()
            exit(1)
        }
    }
}
