import AppKit

// Launch only fresh document instances. Never attach to an existing user's process.
@MainActor final class WorkApps {
    private var launched = [NSRunningApplication]()
    let folder: URL
    init() throws {
        folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/flows/\(UUID())")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    }
    func open(_ bundle: String, file: URL) async throws -> Target {
        guard file.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL || file.deletingLastPathComponent().path == folder.path,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier:bundle) else { throw Problem("Missing application or test document") }
        let existing = NSRunningApplication.runningApplications(withBundleIdentifier:bundle).map(\.processIdentifier)
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.allowsRunningApplicationSubstitution = false
        config.arguments = ["-ApplePersistenceIgnoreState","YES"]
        let app = try await NSWorkspace.shared.open([file],withApplicationAt:url,configuration:config)
        guard !existing.contains(app.processIdentifier), app.bundleIdentifier == bundle, let name = app.localizedName else {
            throw Problem("Could not isolate the document in a new app instance.")
        }
        launched.append(app)
        let target = Target(id:app.processIdentifier,name:name,launched:app.launchDate)
        let root = AXUIElementCreateApplication(target.id)
        for _ in 0..<60 {
            var w:CFTypeRef?, title:CFTypeRef?
            if AXUIElementCopyAttributeValue(root,kAXFocusedWindowAttribute as CFString,&w) == .success,
               let w, CFGetTypeID(w) == AXUIElementGetTypeID(),
               AXUIElementCopyAttributeValue(w as! AXUIElement,kAXTitleAttribute as CFString,&title) == .success,
               let title = title as? String, title.contains(file.deletingPathExtension().lastPathComponent) {
                try await Task.sleep(for:.milliseconds(500))
                return target
            }
            try await Task.sleep(for:.milliseconds(150))
        }
        throw Problem("No focused project document in \(name)")
    }
    func close() {
        for app in launched where !app.isTerminated {
            // Only terminate processes we started with a single disposable project file.
            let root = AXUIElementCreateApplication(app.processIdentifier)
            var windows:CFTypeRef?
            if AXUIElementCopyAttributeValue(root,kAXWindowsAttribute as CFString,&windows) == .success,
               let list = windows as? [AXUIElement], list.count == 1 {
                var title:CFTypeRef?
                if AXUIElementCopyAttributeValue(list[0],kAXTitleAttribute as CFString,&title) == .success,
                   (title as? String)?.contains("OpenSkyDiveTrial") == true { _ = app.forceTerminate() }
            }
        }
    }
    func graphic(_ index:Int) throws -> URL {
        let file = folder.appendingPathComponent("OpenSkyDiveTrial-board\(index).png")
        let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:800,pixelsHigh:520,bitsPerSample:8,samplesPerPixel:4,
            hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:bitmap)
        NSColor.white.setFill()
        NSRect(x:0,y:0,width:800,height:520).fill()
        func text(_ value:String,_ x:Int,_ y:Int,_ size:CGFloat) {
            (value as NSString).draw(at:NSPoint(x:x,y:y),withAttributes:[.font:NSFont.boldSystemFont(ofSize:size),.foregroundColor:NSColor.black])
        }
        switch index {
        case 0:
            text("Units shipped",56,427,41)
            for (i,h) in [150,300,85].enumerated() {
                [NSColor.systemBlue,.systemOrange,.systemGreen][i].setFill()
                NSRect(x:90+235*i,y:82,width:136,height:h).fill()
                text(["EAST","WEST","NORTH"][i],92+235*i,27,32)
            }
        case 1:
            text("Design review",68,394,52)
            text("Tuesday   14:30",68,222,63)
            text("Room: Maple",68,96,46)
        case 4:
            NSColor.red.setFill()
            NSBezierPath(ovalIn:NSRect(x:60,y:120,width:280,height:280)).fill()
            NSColor.blue.setFill()
            NSRect(x:460,y:120,width:280,height:280).fill()
        default:
            text("Service status",55,423,40)
            for (i,title) in ["Search","Storage","Billing"].enumerated() {
                (i == 2 ? NSColor.red : NSColor.green).setFill()
                NSBezierPath(ovalIn:NSRect(x:92,y:309-121*i,width:68,height:68)).fill()
                text(title,195,310-121*i,49)
            }
        }
        try bitmap.representation(using:.png,properties:[:])!.write(to:file)
        return file
    }
    func document(_ value: String) throws -> URL {
        let file = folder.appendingPathComponent("OpenSkyDiveTrial-report.txt")
        try value.write(to:file,atomically:true,encoding:.utf8)
        return file
    }
}
