import AppKit
let pid = pid_t(CommandLine.arguments[1])!
guard let app = NSRunningApplication(processIdentifier:pid), app.bundleIdentifier == "local.tandem.mac", app.executableURL?.path == FileManager.default.currentDirectoryPath + "/.build/Tandem.app/Contents/MacOS/Tandem" else {exit(1)}
let root = AXUIElementCreateApplication(pid)
func attr(_ node:AXUIElement,_ name:String)->AnyObject? {
    var val:CFTypeRef?
    AXUIElementCopyAttributeValue(node,name as CFString,&val)
    return val
}
let labPID = pid_t(CommandLine.arguments[2])!
let web = CommandLine.arguments.last == "web"
let pointer = CommandLine.arguments.last == "pointer"
let launch = CommandLine.arguments.last == "launch"
let cross = CommandLine.arguments.count == 4 && !pointer && !web && !launch
guard let lab = NSRunningApplication(processIdentifier:labPID),
      pointer ? lab.executableURL?.path == FileManager.default.currentDirectoryPath + "/.build/pilot/CanvasTrial.app/Contents/MacOS/CanvasTrial" :
      cross ? lab.bundleIdentifier == "com.apple.Preview" :
          lab.executableURL?.path == FileManager.default.currentDirectoryPath + "/.build/check/Lab" else {exit(2)}
let sourceName = lab.localizedName! + " · " + String(labPID)
func label(_ node:AXUIElement) -> String {
    [attr(node,"AXDescription"),attr(node,"AXTitle"),attr(node,"AXValue")].compactMap{$0 as? String}.joined(separator:" ")
}
func find(_ node: AXUIElement,_ role: String,_ text:String, _ depth:Int = 0) -> AXUIElement? {
    if depth>12 { return nil }
    let kind = attr(node,"AXRole") as? String
    if kind == role && (text.isEmpty || label(node).contains(text)) { return node }
    for child in attr(node,"AXChildren") as? [AXUIElement] ?? [] {
        if let result = find(child,role,text,depth+1) {return result}
    }
    return nil
}
func wait(_ node: AXUIElement,_ role:String,_ text:String,seconds:Double = 4) -> AXUIElement {
    let end = Date().addingTimeInterval(seconds)
    repeat {
        if let found = find(node,role,text) {return found}
        Thread.sleep(forTimeInterval:0.12)
    } while Date()<end
    func describe(_ n:AXUIElement,_ d:Int) {
        guard d < 18 else {return}
        let r = attr(n,"AXRole") as? String ?? ""
        if r == "AXStaticText" || r == "AXButton" { print(d,r,label(n).prefix(100)) }
        guard !["AXPopUpButton","AXMenuButton"].contains(r) else {return}
        for child in attr(n,"AXChildren") as? [AXUIElement] ?? [] { describe(child,d+1) }
    }
    describe(node,0)
    print("FAIL missing",role,text)
    exit(3)
}
func press(_ node:AXUIElement) {
    guard AXUIElementPerformAction(node,kAXPressAction as CFString) == .success else { print("FAIL pressing",label(node));exit(4) }
    Thread.sleep(forTimeInterval:0.35)
}
func key(_ code:CGKeyCode, flags:CGEventFlags = []) {
    // Never post a key to the global event stream or another Tandem instance.
    for down in [true,false] {
        let event = CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:down)!
        event.flags = flags
        event.postToPid(pid)
    }
    Thread.sleep(forTimeInterval:0.45)
}
let bar = wait(root,"AXWindow","Control computer")
let input = wait(bar,"AXTextField","")
_ = wait(bar,"AXButton","Dictate")
guard attr(input,"AXFocused") as? Bool == true, find(root,"AXRadioButton","Live Mac") == nil else {
    print("FAIL startup should focus only the command field");exit(11)
}
print("PASS compact startup with focused field and microphone, workspace hidden")
if launch {
    let w = bar
    let draft = "去 youtube 打开 ishowspeed 的主页，用 edge"
    guard AXUIElementSetAttributeValue(input,kAXValueAttribute as CFString,draft as CFString) == .success else {exit(6)}
    Thread.sleep(forTimeInterval:0.3)
    key(36)
    _ = wait(w,"AXStaticText","https://www.youtube.com/@ishowspeed")
    _ = wait(w,"AXStaticText","Microsoft Edge.app")
    _ = wait(w,"AXButton","用 Microsoft Edge 打开")
    _ = wait(w,"AXStaticText","尚未核实")
    print("PASS packaged app, blank target and Chinese request → review specific browser and inferred handle")
    press(wait(w,"AXButton","返回修改"))
    let restored = wait(w,"AXTextField","")
    guard attr(restored,"AXValue") as? String == draft else { print("Draft lost"); exit(12) }
    guard attr(restored,"AXFocused") as? Bool == true else { print("Draft lost focus"); exit(13) }
    key(36)
    _ = wait(w,"AXButton","返回修改")
    key(53)
    _ = wait(w,"AXTextField","")
    key(53)
    guard find(root,"AXTextField","") == nil else { print("Esc did not hide the bar"); exit(14) }
    key(45,flags:.maskCommand)
    let reopened = wait(root,"AXTextField","")
    guard attr(reopened,"AXValue") as? String == draft, attr(reopened,"AXFocused") as? Bool == true else {exit(15)}
    print("PASS Return, edit, Esc, reopen with exact draft. No browser dispatch")
    func submit(_ command:String) {
        let entry = wait(root,"AXTextField","")
        _ = AXUIElementSetAttributeValue(entry,kAXFocusedAttribute as CFString,kCFBooleanTrue)
        guard AXUIElementSetAttributeValue(entry,kAXValueAttribute as CFString,command as CFString) == .success else {exit(16)}
        Thread.sleep(forTimeInterval:0.25)
        key(36)
    }
    submit("留个便签：下周复查")
    _ = wait(root,"AXStaticText","下周复查")
    submit("清除标注")
    guard find(root,"AXStaticText","下周复查") == nil else { print("Note still visible"); exit(17) }
    print("PASS screen note created and cleared without writing to a file")
    let labRoot = AXUIElementCreateApplication(labPID)
    let moved = AXUIElementSetAttributeValue(labRoot,kAXFrontmostAttribute as CFString,kCFBooleanTrue)
    RunLoop.current.run(until:Date().addingTimeInterval(0.6))
    guard attr(labRoot,kAXFrontmostAttribute) as? Bool == true else { print("Trial is not active",moved.rawValue); exit(18) }
    _ = AXUIElementSetAttributeValue(root,kAXFrontmostAttribute as CFString,kCFBooleanTrue)
    Thread.sleep(forTimeInterval:0.4)
    submit("圈出 Increment")
    _ = wait(root,"AXStaticText","Showing")
    _ = wait(labRoot,"AXStaticText","Count 0")
    print("PASS command resolved the prior app and showed the named control without pressing it")
    submit("清除标注")
    let slider = wait(labRoot,"AXScrollBar","")
    let before = attr(slider,"AXValue") as? Double
    submit("往下滚动")
    _ = wait(root,"AXStaticText","verified by readback")
    guard let before, let after = attr(slider,"AXValue") as? Double, after > before else { print("No scroll");exit(19) }
    print("PASS one background scroll without a confirmation, independent readback",before,after)
    exit(0)
}
key(31,flags:[.maskCommand,.maskShift])
let w = wait(root,"AXWindow","Tandem")
_ = wait(w,"AXStaticText","Apple Intelligence")
_ = wait(w,"AXStaticText","Accessibility allowed")
print("PASS packaged app launched, local planner and AX access")
if web {
    press(wait(w,"AXRadioButton","Web"))
    press(wait(w,"AXCheckBox","Extended"))
    press(wait(w,"AXRadioButton","75 min"))
    press(wait(w,"AXButton","Open web window"))
    press(wait(w,"AXButton","Use sample request"))
    Thread.sleep(forTimeInterval:1.2)
    press(wait(w,"AXButton","Inspect"))
    _ = wait(w,"AXStaticText","0/100 actions")
    _ = wait(root,"AXButton","Live Talk")
    print("PASS packaged Extended budget and Live Talk available without activating microphone")
    let auto = wait(w,"AXCheckBox","Continue locally")
    Thread.sleep(forTimeInterval:NSEvent.doubleClickInterval+0.5)
    press(auto)
    press(wait(w,"AXRadioButton","Deliberate"))
    press(wait(w,"AXButton","Plan locally"))
    for (operation,item) in [("choose","Region"),("press","Show stock")] {
        let action = wait(w,"AXButton","Approve " + operation,seconds:100)
        _ = wait(w,"AXStaticText","“"+item+"”")
        if operation == "choose" { _ = wait(w,"AXStaticText","\"West\"") }
        Thread.sleep(forTimeInterval:NSEvent.doubleClickInterval+0.4)
        press(wait(w,"AXButton","Show on page"))
        guard find(w,"AXStaticText","Couldn’t locate") == nil,
              find(w,"AXButton","Approve " + operation) != nil else { print("FAIL web outline"); exit(10) }
        print("PASS Show on page retained approval",item)
        press(wait(w,"AXCheckBox","I checked"))
        press(action)
    }
    let page = wait(root,"AXWindow","Tandem Web")
    _ = wait(page,"AXStaticText","West stock: 42",seconds:10)
    print("PASS packaged web workspace, local continuous mode and AX readback West stock: 42")
    exit(0)
}
let picker = wait(w,"AXPopUpButton","Target app")
press(picker)
let chosen = wait(picker,"AXMenuItem",sourceName)
press(chosen)
guard label(picker).contains(sourceName) else {print("FAIL no target selected");exit(5)}
var destination: pid_t = 0
if cross {
    destination = Int32(CommandLine.arguments[3])!
    guard let dest = NSRunningApplication(processIdentifier:destination), dest.bundleIdentifier == "com.apple.TextEdit" else {exit(7)}
    let menu = wait(w,"AXMenuButton","Add next app")
    press(menu)
    press(wait(menu,"AXMenuItem",dest.localizedName! + " · " + String(destination)))
    _ = wait(w,"AXStaticText","2  " + dest.localizedName!)
    print("PASS selected isolated Preview and TextEdit")
}
let field = wait(w,"AXTextField","")
let request = pointer ? "Click the red circle." : cross ? "Read the bar chart. Pass the name of the region with the tallest bar to the next app, then write that name alone in the document." : "Replace the Title field with just the word Orchid."
_ = AXUIElementSetAttributeValue(field,kAXFocusedAttribute as CFString,kCFBooleanTrue)
guard AXUIElementSetAttributeValue(field,kAXValueAttribute as CFString,request as CFString) == .success else {exit(6)}
Thread.sleep(forTimeInterval:0.5)
press(wait(w,"AXButton","Inspect"))
let plan = wait(w,"AXButton","Plan locally")
Thread.sleep(forTimeInterval:NSEvent.doubleClickInterval+0.5)
if pointer {
    _ = wait(w,"AXStaticText","Color Board")
    press(wait(w,"AXButton","Window image"))
    let pixels = wait(w,"AXCheckBox","Use every visible pixel")
    Thread.sleep(forTimeInterval:NSEvent.doubleClickInterval+0.45)
    press(pixels)
    press(wait(w,"AXCheckBox","Plan a mouse"))
    press(wait(w,"AXButton","Plan locally"))
    let approval = wait(w,"AXCheckBox","I checked",seconds:90)
    _ = wait(w,"AXButton","Inspect or adjust")
    let match = wait(w,"AXStaticText","[2")
    guard label(match).range(of:#"\[2[0-9][0-9], 5[0-9][0-9]\]"#,options:.regularExpression) != nil else {
        print("Unexpected location",label(match))
        exit(16)
    }
    Thread.sleep(forTimeInterval:NSEvent.doubleClickInterval+0.35)
    press(approval)
    press(wait(w,"AXButton","Approve click"))
    let board = AXUIElementCreateApplication(labPID)
    _ = wait(w,"AXButton","Plan locally",seconds:10)
    _ = wait(board,"AXStaticText","Red selected",seconds:5)
    press(wait(w,"AXButton","Stop"))
    print("PASS packaged screenshot consent, local model, pointer preview, approval, real custom view click and stop")
    exit(0)
}
if cross {
    _ = wait(w,"AXStaticText","TandemTrial-board0.png")
    press(wait(w,"AXButton","Window image"))
    let pixels = wait(w,"AXCheckBox","Use every visible pixel")
    Thread.sleep(forTimeInterval:NSEvent.doubleClickInterval+0.45)
    press(pixels)
    press(wait(w,"AXButton","Plan locally"))
    let handoff = wait(w,"AXCheckBox","I approve this text",seconds:75)
    _ = wait(w,"AXStaticText","PID " + String(destination))
    _ = wait(w,"AXStaticText","\"WEST\"")
    Thread.sleep(forTimeInterval:NSEvent.doubleClickInterval+0.4)
    press(handoff)
    press(wait(w,"AXButton","Approve handoff"))
    _ = wait(w,"AXStaticText","TandemTrial-report.txt",seconds:10)
    let destPlan = wait(w,"AXButton","Plan locally")
    Thread.sleep(forTimeInterval:NSEvent.doubleClickInterval+0.4)
    press(destPlan)
    let approve = wait(w,"AXCheckBox","I checked",seconds:75)
    _ = wait(w,"AXStaticText","\"Draft\"")
    _ = wait(w,"AXStaticText","\"WEST\"")
    Thread.sleep(forTimeInterval:NSEvent.doubleClickInterval+0.4)
    press(approve)
    press(wait(w,"AXButton","Approve replacement"))
    _ = wait(w,"AXStaticText","Approved text read back")
    guard let doc = (attr(AXUIElementCreateApplication(destination),"AXWindows") as? [AXUIElement])?.first,
          label(doc).contains("TandemTrial-report") else {exit(8)}
    let body = wait(doc,"AXTextArea","WEST")
    guard attr(body,"AXValue") as? String == "WEST" else {exit(9)}
    print("PASS packaged Preview pixels → local model → approved transfer → TextEdit → independent exact readback WEST")
    exit(0)
}
press(plan)
let confirm = wait(w,"AXCheckBox","I checked",seconds:80)
_ = wait(w,"AXStaticText","Replace “Title”")
_ = wait(w,"AXStaticText","\"Orchid\"")
Thread.sleep(forTimeInterval:NSEvent.doubleClickInterval+0.5)
press(wait(w,"AXButton","Highlight"))
press(confirm)
press(wait(w,"AXButton","Approve replacement"))
_ = wait(w,"AXStaticText","Verified the requested field")
guard let testWindow = (attr(AXUIElementCreateApplication(labPID),"AXWindows") as? [AXUIElement])?.first else {exit(12)}
_ = wait(testWindow,"AXTextField","Orchid")
print("PASS packaged SwiftUI > Apple Intelligence > risk confirmation > real AX replacement > independent readback")
