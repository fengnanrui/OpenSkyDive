import AppKit

final class Tile: NSView, NSDraggingSource {
    var source = false
    let type = NSPasteboard.PasteboardType("local.openskydive.test.tile")
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill();bounds.fill()
        (source ? NSColor.systemRed : NSColor.systemBlue).setFill()
        NSRect(x:100,y:90,width:180,height:140).fill()
    }
    override func mouseDragged(with event:NSEvent) {
        guard source else { return }
        let item = NSPasteboardItem()
        item.setString("Marigold",forType:type)
        let drag = NSDraggingItem(pasteboardWriter:item)
        drag.setDraggingFrame(NSRect(x:182,y:152,width:16,height:16),contents:NSImage(systemSymbolName:"leaf",accessibilityDescription:nil))
        beginDraggingSession(with:[drag],event:event,source:self)
    }
    func draggingSession(_ session:NSDraggingSession,sourceOperationMaskFor context:NSDraggingContext) -> NSDragOperation { .copy }
    override func draggingEntered(_ sender:any NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender:any NSDraggingInfo) -> Bool {
        guard !source, NSRect(x:100,y:90,width:180,height:140).contains(sender.draggingLocation),
              sender.draggingPasteboard.string(forType:type) == "Marigold" else { return false }
        window?.title = "Received Marigold"
        return true
    }
}
let app = NSApplication.shared
app.setActivationPolicy(.regular)
func openTile(_ source:Bool) -> NSWindow {
    let w = NSWindow(contentRect:NSRect(x:source ? 60:440,y:180,width:380,height:320),styleMask:[.titled,.closable],backing:.buffered,defer:false)
    w.title = source ? "Source" : "Receiver"
    let v = Tile(frame:w.contentView!.bounds)
    v.source = source
    if !source { v.registerForDraggedTypes([v.type]) }
    w.contentView = v
    w.makeKeyAndOrderFront(nil)
    return w
}
let receiver = CommandLine.arguments.contains("sender") ? nil : openTile(false)
let sender = CommandLine.arguments.contains("receiver") ? nil : openTile(true)
app.activate(ignoringOtherApps:true)
app.run()
