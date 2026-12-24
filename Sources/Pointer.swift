import AppKit

struct PointerPath {
    let windowID: CGWindowID
    let points: [CGPoint]
    let control: Control

    init(_ proposal: Proposal, frame: VisualFrame) throws {
        guard proposal.operation.pointer, frame.scope == .window, let windowID = frame.windowID,
              !frame.bounds.isEmpty, let raw = proposal.points,
              raw.count == (proposal.operation == .drag ? 4 : 2),
              raw.allSatisfy({ (0...1000).contains($0) }) else {
            throw Problem("Use a window image and valid coordinates.")
        }
        let rect = frame.bounds
        let result = stride(from:0,to:raw.count,by:2).map { i in
            CGPoint(x:rect.minX + rect.width * CGFloat(raw[i])/1000,
                    y:rect.minY + rect.height * CGFloat(raw[i+1])/1000)
        }
        guard result.allSatisfy({ rect.insetBy(dx:2,dy:2).contains($0) && (proposal.operation == .hover || $0.y >= rect.minY + 30) }),
              result.count == 1 || result[0] != result[1] else {
            throw Problem("Pointer paths must stay inside the window content, away from the title bar.")
        }
        self.windowID = windowID
        points = result
        control = Control(id:-2,role:"Window pointer",label:"Window image",value:raw.description,press:false,replace:false)
    }

    // Tiny, normalized patches let an unrelated clock or caret change elsewhere.
    func recheck(_ original: VisualFrame, _ current: VisualFrame) throws {
        guard original.windowID == current.windowID, original.bounds == current.bounds,
              let a = original.image, let b = current.image, a.width == b.width, a.height == b.height else {
            throw Problem("The window moved, resized or changed. Review a new picture.")
        }
        func sample(_ image: CGImage, at p: CGPoint) throws -> [UInt8] {
            let rect = original.bounds
            let x = (p.x - rect.minX) * CGFloat(image.width)/rect.width
            let y = (p.y - rect.minY) * CGFloat(image.height)/rect.height
            let region = CGRect(x:x-28,y:y-28,width:56,height:56).integral
            guard let patch = image.cropping(to:region) else { throw Problem("Cannot inspect the pointer area.") }
            var data = [UInt8](repeating:0,count:24*24*4)
            try data.withUnsafeMutableBytes { bytes in
                guard let context = CGContext(data:bytes.baseAddress,width:24,height:24,bitsPerComponent:8,bytesPerRow:96,
                                              space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)
                else { throw Problem("Cannot compare the pointer area.") }
                context.draw(patch,in:CGRect(x:0,y:0,width:24,height:24))
            }
            return data
        }
        for p in points {
            let lhs = try sample(a,at:p), rhs = try sample(b,at:p)
            let changed = lhs.indices.filter { $0 % 4 != 3 && abs(Int(lhs[$0])-Int(rhs[$0])) > 28 }
            guard changed.count < 40 else { throw Problem("The pointer target changed. Nothing clicked.") }
        }
    }

    private func bind(_ event: CGEvent) {
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer,value:Int64(windowID))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent,value:Int64(windowID))
        event.flags = []
    }

    private func requireIdle() throws {
        try Task.checkCancellation()
        guard !CGEventSource.buttonState(.combinedSessionState,button:.left),
              !CGEventSource.buttonState(.combinedSessionState,button:.right),
              !CGEventSource.buttonState(.combinedSessionState,button:.center) else {
            throw Problem("Release the mouse before approving a gesture.")
        }
    }

    func requirePosition() throws {
        try requireIdle()
        guard let cursor = CGEvent(source:nil)?.location,
              hypot(cursor.x-points[0].x,cursor.y-points[0].y) <= 1.5 else {
            throw Problem("Mouse moved or could not reach the approved point. No click or scroll sent.")
        }
    }

    // Let hover effects settle before the last screenshot and hit test.
    func position() async throws {
        try requireIdle()
        guard let event = CGEvent(mouseEventSource:nil,mouseType:.mouseMoved,
                                  mouseCursorPosition:points[0],mouseButton:.left) else {
            throw Problem("Cannot move the pointer.")
        }
        bind(event)
        event.post(tap:.cghidEventTap)
        try await Task.sleep(for:.milliseconds(120))
        try requirePosition()
    }

    func send(_ op: Operation, to destination: CGPoint? = nil, check: (CGPoint) throws -> Void) async throws {
        guard [.click,.drag,.wheelDown,.wheelUp].contains(op) else {throw Problem("Unsupported mouse operation.")}
        let start = points[0]
        try check(start)
        if op == .wheelDown || op == .wheelUp {
            guard let event = CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:1,
                                      wheel1:op == .wheelDown ? -330 : 330,wheel2:0,wheel3:0) else {
                throw Problem("Cannot create wheel event.")
            }
            event.location = start
            bind(event)
            try requirePosition()
            event.post(tap:.cghidEventTap)
            return
        }
        func mouse(_ type: CGEventType, at point: CGPoint) throws -> CGEvent {
            guard let event = CGEvent(mouseEventSource:nil,mouseType:type,mouseCursorPosition:point,mouseButton:.left) else {
                throw Problem("Cannot create pointer event.")
            }
            bind(event)
            event.setIntegerValueField(.mouseEventClickState,value:1)
            return event
        }
        if let destination {
            for i in 1...24 {
                let t = CGFloat(i)/24
                try check(CGPoint(x:start.x+(destination.x-start.x)*t,y:start.y+(destination.y-start.y)*t))
            }
        }
        let down = try mouse(.leftMouseDown,at:start)
        let up = try mouse(.leftMouseUp,at:start)
        try requirePosition()
        down.post(tap:.cghidEventTap)
        // Balance the system mouse-down even when the task is cancelled mid-drag.
        defer { up.post(tap:.cghidEventTap) }
        guard op == .drag else { return }
        let end = destination ?? points[1]
        do {
            for i in 1...24 {
                try await Task.sleep(for:.milliseconds(16))
                let t = CGFloat(i)/24
                let p = CGPoint(x:start.x + (end.x-start.x)*t,y:start.y + (end.y-start.y)*t)
                try check(p)
                if op == .drag {
                    guard let cursor = CGEvent(source:nil)?.location, hypot(cursor.x-up.location.x,cursor.y-up.location.y) < 3 else {
                        throw Problem("Pointer moved during drag.")
                    }
                }
                try Task.checkCancellation()
                let event = try mouse(.leftMouseDragged,at:p)
                up.location = p
                event.post(tap:.cghidEventTap)
            }
            if destination != nil {
                try await Task.sleep(for:.milliseconds(160))
                try check(end)
            }
        } catch {
            throw Problem("Drag interrupted. Mouse released at the last position. Inspect the result.")
        }
    }
}
