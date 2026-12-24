import AppKit

final class Handler: NSObject {
    let status = NSTextField(labelWithString: "Count 0")
    var count = 0
    var onIncrement: (() -> Void)?
    @objc func increment() {
        count += 1
        onIncrement?()
        status.stringValue = "Count \(count)"
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let w = NSWindow(contentRect: NSRect(x: 72,y: 100,width:430,height:490),
                 styleMask: [.titled,.closable], backing: .buffered, defer: false)
w.title = "OpenSkyDive Lab"
let box = w.contentView!
let handler = Handler()
func add(_ view: NSView, _ y: CGFloat) {
    view.frame = NSRect(x: 24,y:y,width:380,height:30)
    box.addSubview(view)
}
let field = NSTextField(string:"Before")
field.setAccessibilityLabel("Title")
add(field, 340)
let other = NSTextField(string:"Sample")
other.setAccessibilityLabel("Subtitle")
add(other, 300)
field.nextKeyView = other
let secret = NSSecureTextField(string:"ShouldNeverAppear")
add(secret,260)
let ordinary = NSTextField(string:"private@example.com")
add(ordinary,220)
add(NSButton(title:"Increment",target:handler,action:#selector(Handler.increment)),180)
add(handler.status,140)
let scroll = NSScrollView(frame:NSRect(x:24,y:10,width:380,height:120))
scroll.hasVerticalScroller = true
scroll.autohidesScrollers = false
let list = NSTextView(frame: NSRect(x:0,y:0,width:350,height:1500))
let entryCount = CommandLine.arguments.contains("--short") ? 15 : 60
list.string = (0..<entryCount).map { "Entry \($0)" }.joined(separator:"\n")
list.isEditable = false
scroll.documentView = list
box.addSubview(scroll)
let checkBox = NSButton(checkboxWithTitle:"Show legend",target:nil,action:nil)
add(checkBox,390)
let slider = NSSlider(value:25,minValue:0,maxValue:100,target:nil,action:nil)
slider.setAccessibilityLabel("Zoom")
add(slider,430)
handler.onIncrement = {
    // Same role, label, frame, index and text but a different backing AX object.
    let newField = NSTextField(string:field.stringValue)
    newField.setAccessibilityLabel("Title")
    newField.frame = field.frame
    newField.nextKeyView = other
    box.replaceSubview(field,with:newField)
}
if CommandLine.arguments.contains("--background") {
    w.orderBack(nil)
} else {
    w.makeKeyAndOrderFront(nil)
}
w.makeFirstResponder(field)
app.run()
