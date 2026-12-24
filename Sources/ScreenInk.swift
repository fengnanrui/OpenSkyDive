import SwiftUI

/// A non-recording layer above one display. Stroke coordinates are local to
/// the panel. On Done all pointer events pass through to the application below.
@MainActor final class ScreenInk:ObservableObject {
    static let shared=ScreenInk()
    static let palette:[NSColor]=[.systemRed,.systemOrange,.systemGreen,.systemCyan,.systemBlue,.white,.black]
    @Published var color=3
    @Published var width:CGFloat=4
    @Published private(set) var drawing=false
    @Published private(set) var count=0
    private var layer:InkPanel?
    private var tools:NSPanel?
    private var view:InkSurface?
    private var display:NSRect?

    func begin()->Bool {
        guard let screen=NSScreen.screens.first(where:{$0.frame.contains(NSEvent.mouseLocation)}) ?? NSScreen.main else {return false}
        setup(screen)
        guard let layer,let view else{return false}
        drawing=true
        // Keep the still blank parts of the panel hit-testable on macOS.
        layer.backgroundColor = NSColor.black.withAlphaComponent(0.01)
        layer.ignoresMouseEvents=false
        layer.makeKeyAndOrderFront(nil)
        layer.makeFirstResponder(view)
        let bar=NSPanel(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        bar.title="OpenSkyDive Pen"
        bar.isOpaque=false
        bar.backgroundColor = .clear
        bar.hidesOnDeactivate=false
        bar.isMovableByWindowBackground=true
        bar.level=NSWindow.Level(rawValue:layer.level.rawValue+1)
        let host=NSHostingView(rootView:InkTools(ink:self))
        bar.contentView=host
        let size=host.fittingSize
        bar.setFrame(NSRect(origin:NSPoint(x:screen.visibleFrame.midX-size.width/2,y:screen.visibleFrame.minY+36),size:size),display:true)
        tools?.orderOut(nil)
        tools=bar
        bar.orderFrontRegardless()
        return true
    }

    private func setup(_ screen:NSScreen) {
        if screen.frame==display,layer != nil {return}
        clear()
        let panel=InkPanel(contentRect:screen.frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.title="OpenSkyDive Drawing"
        panel.isOpaque=false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate=false
        panel.hasShadow=false
        panel.level = .floating
        panel.ignoresMouseEvents=true
        panel.sharingType = .none
        let canvas=InkSurface(frame:NSRect(origin:.zero,size:screen.frame.size))
        panel.contentView=canvas
        panel.setFrame(screen.frame,display:true)
        display=screen.frame
        layer=panel
        view=canvas
    }

    func draw(_ points:[CGPoint],color:Int) -> Bool {
        guard points.count>=2,points.count<=180,Self.palette.indices.contains(color),
              let screen=NSScreen.screens.first(where:{ screen in points.allSatisfy {screen.frame.contains($0)} }) else{return false}
        setup(screen)
        guard let layer,let view else {return false}
        view.add(points.map{layer.convertPoint(fromScreen:$0)},color:color,width:width)
        layer.orderFrontRegardless()
        return true
    }

    func finish() {
        drawing=false
        tools?.orderOut(nil)
        tools=nil
        layer?.ignoresMouseEvents=true
        layer?.backgroundColor = .clear
        layer?.resignKey()
        if count==0 {clear()}
    }

    func undo() {view?.undoStroke()}
    func clear() {
        tools?.orderOut(nil)
        layer?.orderOut(nil)
        tools=nil; layer=nil; view=nil; display=nil
        drawing=false; count=0
    }
    fileprivate func updated(_ n:Int) {count=n}
}

private final class InkPanel:NSPanel {
    override var canBecomeKey:Bool { !ignoresMouseEvents }
    override func sendEvent(_ event:NSEvent) {
        if event.type == .keyDown {
            if event.keyCode == 53 {ScreenInk.shared.finish();return}
            if event.keyCode == 6 && event.modifierFlags.contains(.command) {ScreenInk.shared.undo();return}
        }
        super.sendEvent(event)
    }
}

private final class InkSurface:NSView {
    private var strokes=[(NSBezierPath,NSColor)]()
    private var pen: NSBezierPath?
    override var acceptsFirstResponder:Bool {true}
    override func acceptsFirstMouse(for event:NSEvent?) ->Bool {true}
    override func resetCursorRects(){ addCursorRect(bounds,cursor:.crosshair) }
    func add(_ points:[CGPoint],color:Int,width:CGFloat) {
        guard let first=points.first else{return}
        let path=NSBezierPath()
        path.lineWidth=width
        path.lineJoinStyle = .round
        path.lineCapStyle = .round
        path.move(to:first)
        path.line(to:CGPoint(x:first.x+0.01,y:first.y))
        for p in points.dropFirst(){path.line(to:p)}
        strokes.append((path,ScreenInk.palette[color]))
        if strokes.count>256 {strokes.removeFirst()}
        ScreenInk.shared.updated(strokes.count)
        needsDisplay=true
    }
    override func mouseDown(with event:NSEvent) {
        add([convert(event.locationInWindow,from:nil)],color:ScreenInk.shared.color,width:ScreenInk.shared.width)
        pen=strokes.last?.0
    }
    override func mouseDragged(with event:NSEvent) {
        guard let pen,pen.elementCount<20000 else{return}
        let p=convert(event.locationInWindow,from:nil)
        guard bounds.contains(p) else{return}
        pen.line(to:p)
        needsDisplay=true
    }
    override func mouseUp(with event:NSEvent) {pen=nil}
    func undoStroke(){
        pen=nil
        _=strokes.popLast()
        ScreenInk.shared.updated(strokes.count)
        needsDisplay=true
    }
    override func draw(_ dirtyRect:NSRect) {
        for (path,color) in strokes where path.bounds.insetBy(dx:-12,dy:-12).intersects(dirtyRect) {
            color.setStroke()
            path.stroke()
        }
    }
}

private struct InkTools:View {
    @ObservedObject var ink:ScreenInk
    var body:some View {
        HStack(spacing:10) {
            Image(systemName:"pencil.tip")
            ForEach(ScreenInk.palette.indices,id:\.self){i in
                Button {ink.color=i} label:{
                    Circle().fill(Color(nsColor:ScreenInk.palette[i])).frame(width:19,height:19)
                        .overlay(Circle().stroke(Color.primary.opacity(ink.color==i ? 0.9:0.15),lineWidth:ink.color==i ? 2:1))
                }.accessibilityLabel(["Red","Orange","Green","Cyan","Blue","White","Black"][i])
            }
            Slider(value:$ink.width,in:2...14).frame(width:80).accessibilityLabel("Thickness")
            Divider().frame(height:20)
            Button {ink.undo()} label:{Image(systemName:"arrow.uturn.backward")}.disabled(ink.count==0).help("Undo · ⌘Z")
            Button {ink.clear()} label:{Image(systemName:"trash")}.help("Clear drawing")
            Button("Done"){ink.finish()}.bold().help("Keep drawing and let clicks through · Esc")
        }.buttonStyle(.plain).padding(.horizontal,18).padding(.vertical,13).background(.regularMaterial,in:Capsule())
    }
}
