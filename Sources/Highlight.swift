import AppKit

@MainActor
final class Highlight {
    static let shared = Highlight()
    private var panel: NSPanel?
    private var timer: Task<Void, Never>?

    func show(_ frame: CGRect) {
        clear()
        guard let screen = NSScreen.screens.first else { return }
        let rect = CGRect(x:frame.minX,y:screen.frame.maxY-frame.maxY,width:frame.width,height:frame.height)
        guard NSScreen.screens.contains(where:{ $0.frame.intersects(rect) }) else { return }
        let box = NSPanel(contentRect:rect.insetBy(dx:-4,dy:-4), styleMask:[.borderless,.nonactivatingPanel], backing:.buffered, defer:false)
        box.isOpaque = false
        box.ignoresMouseEvents = true
        box.backgroundColor = .clear
        box.level = .floating
        box.hasShadow = false
        box.contentView?.wantsLayer = true
        box.contentView?.layer?.borderColor = NSColor.systemOrange.cgColor
        box.contentView?.layer?.borderWidth = 4
        box.contentView?.layer?.cornerRadius = 8
        box.orderFrontRegardless()
        panel = box
        timer = Task {
            do { try await Task.sleep(for:.seconds(2)) } catch { return }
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
