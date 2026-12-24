import SwiftUI

@MainActor
final class Highlight {
    static let shared = Highlight()
    private var panel: NSPanel?
    private var timer: Task<Void, Never>?
    private var note: NSPanel?

    func present(_ command:ScreenCommand, frame:CGRect?, target:Target?) -> Bool {
        switch command {
        case .pen: return ScreenInk.shared.begin()
        case .undoInk: ScreenInk.shared.undo(); return true
        case .finishInk: ScreenInk.shared.finish(); return true
        case .clear:
            ScreenInk.shared.clear()
            clear()
            note?.orderOut(nil)
            note = nil
            return true
        case .note(let text):
            guard let screen = NSScreen.screens.first(where:{ $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return false }
            note?.orderOut(nil)
            let pin = NSPanel(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            pin.title = "OpenSkyDive Note"
            pin.level = .floating
            pin.isMovableByWindowBackground = true
            pin.isOpaque = false
            pin.backgroundColor = .clear
            pin.hidesOnDeactivate = false
            let body = HStack(alignment:.top,spacing:10) {
                Image(systemName:"pin.fill").foregroundStyle(.orange)
                Text(verbatim:text).fixedSize(horizontal:false,vertical:true)
                Spacer(minLength:0)
                Button { [weak pin] in pin?.orderOut(nil) } label: {
                    Image(systemName:"xmark.circle.fill")
                }.buttonStyle(.plain).accessibilityLabel("Dismiss note")
            }.padding(14).frame(width:246).background(.regularMaterial,in:RoundedRectangle(cornerRadius:16))
            pin.contentView = NSHostingView(rootView:body)
            pin.setFrameTopLeftPoint(CGPoint(x:screen.visibleFrame.maxX-264,y:screen.visibleFrame.maxY-18))
            pin.orderFrontRegardless()
            note = pin
            return pin.isVisible
        case .mark:
            guard let frame, !frame.isEmpty, let target else { return false }
            var element:AXUIElement?
            var owner:pid_t = 0
            guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(frame.midX),Float(frame.midY),&element) == .success,
                  let element, AXUIElementGetPid(element,&owner) == .success, owner == target.id else { return false }
            show(frame,point:true)
            return panel?.isVisible == true
        case .scroll: return false
        }
    }

    func show(_ frame: CGRect, point:Bool = false) {
        clear()
        guard let screen = NSScreen.screens.first else { return }
        let rect = CGRect(x:frame.minX,y:screen.frame.maxY-frame.maxY,width:frame.width,height:frame.height)
        guard NSScreen.screens.contains(where:{ $0.frame.intersects(rect) }) else { return }
        let box = NSPanel(contentRect:rect.insetBy(dx:point ? -30 : -4,dy:point ? -30 : -4), styleMask:[.borderless,.nonactivatingPanel], backing:.buffered, defer:false)
        box.title = "OpenSkyDive Highlight"
        box.isOpaque = false
        box.ignoresMouseEvents = true
        box.backgroundColor = .clear
        box.level = .floating
        box.hasShadow = false
        box.hidesOnDeactivate = false
        let ring = RoundedRectangle(cornerRadius:8)
            .strokeBorder(point ? Color.cyan : .orange,lineWidth:3)
            .frame(width:rect.width+8,height:rect.height+8)
            .overlay(alignment:.bottomTrailing) {
                if point {
                    Image(systemName:"cursorarrow").font(.system(size:26,weight:.bold))
                        .foregroundStyle(.cyan).shadow(color:.black.opacity(0.65),radius:2)
                        .offset(x:14,y:18)
                }
            }.padding(point ? 26 : 0)
        box.contentView = NSHostingView(rootView:ring)
        box.orderFrontRegardless()
        panel = box
        timer = Task {
            do { try await Task.sleep(for:.seconds(point ? 5 : 2)) } catch { return }
            clear()
        }
    }

    func clear() {
        timer?.cancel()
        timer = nil
        panel?.orderOut(nil)
        panel = nil
    }
}
