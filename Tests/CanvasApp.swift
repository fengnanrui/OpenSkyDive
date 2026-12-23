import AppKit
import WebKit

final class Board: NSView {
    let status = NSTextField(labelWithString:"Ready")
    var grabbed = false
    var endpoint: CGPoint?
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        bounds.fill()
        NSColor.systemRed.setFill()
        NSBezierPath(ovalIn:NSRect(x:95,y:145,width:170,height:170)).fill()
        NSColor.systemBlue.setFill()
        NSRect(x:455,y:145,width:170,height:170).fill()
        if let p = endpoint {
            NSColor.yellow.setFill()
            NSBezierPath(ovalIn:NSRect(x:p.x-15,y:p.y-15,width:30,height:30)).fill()
        }
    }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow,from:nil)
        grabbed = hypot(p.x-180,p.y-230) < 85
        if grabbed { status.stringValue = "Red selected" }
        else {
            let source = event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) ?? -1
            status.stringValue = "Missed \(Int(p.x)) \(Int(p.y)) from PID \(source) at \(String(describing:event.cgEvent?.location))"
        }
    }
    override func mouseDragged(with event:NSEvent) {
        if grabbed { status.stringValue = "Moving"; endpoint = convert(event.locationInWindow,from:nil); needsDisplay = true }
    }
    override func mouseUp(with event:NSEvent) {
        if grabbed, let endpoint {
            status.stringValue = NSRect(x:455,y:145,width:170,height:170).contains(endpoint) ? "Dropped on blue" : "Released early"
        }
        grabbed = false
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
func window(_ title:String) -> NSWindow {
    let w = NSWindow(contentRect:NSRect(x:80,y:115,width:720,height:460),styleMask:[.titled,.closable],backing:.buffered,defer:false)
    w.title = title
    return w
}
let webWindow = window("Workshop")
let config = WKWebViewConfiguration()
config.websiteDataStore = .nonPersistent()
let web = WKWebView(frame:.zero,configuration:config)
webWindow.contentView = web
web.loadHTMLString("""
<!doctype html><meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'">
<style>body {margin:0;font:24px system-ui;background:white;color:black} header{height:80px;line-height:80px;text-align:center} button{font:bold 30px system-ui;background:#125ec9;color:white;border:none;border-radius:16px;width:260px;height:110px;position:absolute;left:230px;top:175px} main{height:1400px;text-align:center}canvas{position:absolute;left:100px;top:550px}</style>
<header id="status">Inventory dashboard</header>
<main><section id="card"><button id="filter">Show stock</button></section><canvas id="chart" width="520" height="220"></canvas></main>
<script>
let chart=document.getElementById('chart'),ctx=chart.getContext('2d');
ctx.fillStyle='green';ctx.fillRect(0,0,520,220);
document.getElementById('filter').onclick=()=>{document.getElementById('card').innerHTML='<button>In stock</button>';document.title="Stock shown";document.getElementById('status').textContent='Stock shown'};
chart.onclick=()=>{document.title="Canvas selected";ctx.fillStyle='orange';ctx.fillRect(0,0,520,220)};
window.onscroll=()=>{if(scrollY>100)document.title='Chart visible'};
</script>
""",baseURL:nil)
final class Observe: NSObject {
    var token: NSKeyValueObservation?
}
let observe = Observe()
observe.token = web.observe(\.title,options:[.new]) { view,_ in
    if let title = view.title, !title.isEmpty { webWindow.title = title }
}
webWindow.makeKeyAndOrderFront(nil)
let boardWindow = window("Color Board")
let board = Board(frame:boardWindow.contentView!.bounds)
boardWindow.contentView = board
board.status.frame = NSRect(x:32,y:28,width:600,height:34)
board.status.font = .systemFont(ofSize:24)
board.status.textColor = .black
board.addSubview(board.status)
boardWindow.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps:true)
app.run()
