import AppKit
import ScreenCaptureKit
import Vision

enum ImageScope: String, Sendable { case window, display }

/// Pixels are never part of a Codable AX snapshot, a history turn or an event.
struct VisualFrame: Sendable {
    let jpeg: Data
    let bounds: CGRect
    let scope: ImageScope
    var windowID: CGWindowID? = nil
    var image: CGImage? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData,nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source,0,nil)
    }

    func region(for frame: CGRect?) -> [Int]? {
        guard let frame, bounds.width > 0, bounds.height > 0 else { return nil }
        let r = bounds.intersection(frame)
        guard !r.isEmpty else { return nil }
        func unit(_ x: CGFloat, _ span: CGFloat) -> Int { Int((1000*x/span).rounded()) }
        return [unit(r.minX-bounds.minX,bounds.width),unit(r.minY-bounds.minY,bounds.height),
                unit(r.width,bounds.width),unit(r.height,bounds.height)]
    }
}

enum WindowVision {
    /// Bind the exact visible window without using the title (which may carry
    /// account data), then keep only the approved chart's interior.
    static func crop(pid:pid_t,window:CGRect,region:CGRect) async throws -> VisualFrame {
        guard CGPreflightScreenCaptureAccess(),window.contains(region),region.width>=100,region.height>=70 else {
            throw Problem("Allow Screen Recording and bring the chart fully into view.")
        }
        let content=try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
        let windows=content.windows.filter { w in
            w.owningApplication?.processID==pid && w.windowLayer==0 &&
            abs(w.frame.minX-window.minX)<2 && abs(w.frame.minY-window.minY)<2 &&
            abs(w.frame.width-window.width)<2 && abs(w.frame.height-window.height)<2
        }
        guard windows.count==1,let source=windows.first,source.frame.contains(region) else {
            throw Problem("Cannot distinguish this Edge window. Move it slightly and retry.")
        }
        let config=SCStreamConfiguration()
        let scale=min(2,2600/max(window.width,window.height))
        config.width=Int(source.frame.width*scale)
        config.height=Int(source.frame.height*scale)
        config.showsCursor=false
        config.ignoreShadowsSingleWindow=true
        try Task.checkCancellation()
        let image=try await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(desktopIndependentWindow:source),configuration:config)
        try Task.checkCancellation()
        let sx=CGFloat(image.width)/source.frame.width,sy=CGFloat(image.height)/source.frame.height
        let box=CGRect(x:(region.minX-source.frame.minX)*sx,y:(region.minY-source.frame.minY)*sy,
                       width:region.width*sx,height:region.height*sy)
        guard let chart=image.cropping(to:box),let data=NSBitmapImageRep(cgImage:chart).representation(using:.jpeg,properties:[.compressionFactor:0.93]),
              data.count<4_000_000 else {throw Problem("Cannot crop this chart.")}
        return VisualFrame(jpeg:data,bounds:region,scope:.window,windowID:source.windowID)
    }
    static func capture(target: Target, scene: SceneState, scope: ImageScope) async throws -> VisualFrame {
        guard CGPreflightScreenCaptureAccess() else {
            throw Problem("Screen capture needs Screen Recording. Review access in Setup.")
        }
        guard let app = NSRunningApplication(processIdentifier:target.id), app.launchDate == target.launched,
              Policy.allowedApp(target.name,bundle:app.bundleIdentifier), !scene.window.isEmpty,
              !Policy.sensitive(scene.window), scene.window != "[private window]" else {
            throw Problem("Cannot verify the selected window.")
        }
        let list = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
        let matches = list.windows.filter {
            $0.owningApplication?.processID == target.id && $0.title == scene.window && $0.windowLayer == 0
        }
        guard matches.count == 1, let window = matches.first else {
            throw Problem("Select one visible window with an unambiguous matching title.")
        }
        let filter: SCContentFilter
        let area: CGRect
        switch scope {
        case .window:
            filter = SCContentFilter(desktopIndependentWindow:window)
            area = window.frame
        case .display:
            guard let display = list.displays.first(where: { $0.frame.contains(CGPoint(x:window.frame.midX,y:window.frame.midY)) }) else {
                throw Problem("No display contains the center of this window.")
            }
            let openskydive = list.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            filter = SCContentFilter(display:display,excludingApplications:openskydive,exceptingWindows:[])
            area = display.frame
        }
        var result = try await render(filter:filter, area:area,scope:scope)
        result.windowID = window.windowID
        return result
    }

    static func render(filter:SCContentFilter, area:CGRect, scope:ImageScope) async throws -> VisualFrame {
        guard !area.isEmpty else { throw Problem("Invalid capture size.") }
        try Task.checkCancellation()
        let config = SCStreamConfiguration()
        let scale = min(2,1800 / max(area.width,area.height))
        config.width = max(1,Int(area.width * scale))
        config.height = max(1,Int(area.height * scale))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config)
        try Task.checkCancellation()
        guard let data = NSBitmapImageRep(cgImage:image).representation(using:.jpeg,properties:[.compressionFactor:0.9]),
              data.count < 4_000_000 else { throw Problem("Could not encode the screenshot within 4 MB.") }
        return VisualFrame(jpeg:data,bounds:area,scope:scope)
    }

    static func read(target: Target, scene: SceneState) async throws -> String {
        let frame = try await capture(target:target,scene:scene,scope:.window)
        guard let image = frame.image else { throw Problem("Unreadable window image.") }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US","zh-Hans"]
        try VNImageRequestHandler(cgImage:image).perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            .filter { !Policy.sensitive($0) }.prefix(30)
        let result = String(lines.joined(separator:"\n").prefix(1200))
        guard !result.isEmpty else { throw Problem("No readable text in this window.") }
        return result
    }
}

/// Ground the local model in measured text boxes and prominent color regions.
/// All positions refer to the original picture. No new capture or network call.
struct Landmark {
    let name: String
    let x: Int
    let y: Int
    var point: [Int] { [x,y] }

    static func find(in image: CGImage) -> [Landmark] {
        let width = 120, height = 90
        var rgba = [UInt8](repeating:0,count:width*height*4)
        rgba.withUnsafeMutableBytes { bytes in
            guard let c = CGContext(data:bytes.baseAddress,width:width,height:height,bitsPerComponent:8,
                                    bytesPerRow:width*4,space:CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
            c.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
        }
        func color(_ i:Int) -> String {
            let r = Int(rgba[i*4]), g = Int(rgba[i*4+1]), b = Int(rgba[i*4+2])
            let top = max(r,g,b)
            guard top > 68, top - min(r,g,b) > 55 else { return "" }
            if r == top {
                if g > r*3/4 { return "yellow" }
                if g > r*2/5 && g > b { return "orange" }
                return b > r/2 ? "pink" : "red"
            }
            if g == top { return b > g*3/4 ? "cyan" : "green" }
            if g > b*3/4 { return "cyan" }
            return r > b/2 ? "purple" : "blue"
        }
        var colors = (0..<(width*height)).map(color)
        var patches = [(Int,Landmark)]()
        for index in colors.indices where !colors[index].isEmpty {
            let key = colors[index]
            var queue = [index], sumX = 0, sumY = 0, count = 0
            colors[index] = ""
            while let n = queue.popLast() {
                let x = n%width, y = n/width
                count += 1; sumX += x; sumY += y
                for next in [n-width,n+width,n-1,n+1] where colors.indices.contains(next) &&
                    abs(next%width-x) <= 1 && colors[next] == key {
                    colors[next] = ""
                    queue.append(next)
                }
            }
            guard count >= 14, count < width*height*3/4 else { continue }
            let x = (sumX*1000/count+500)/width, y = (sumY*1000/count+500)/height
            patches.append((count,Landmark(name:key+" region",x:x,y:y)))
        }
        var result = patches.sorted { $0.0 > $1.0 }.prefix(14).map(\.1)
        let ocr = VNRecognizeTextRequest()
        ocr.recognitionLanguages = ["en-US","zh-Hans"]
        ocr.recognitionLevel = .accurate
        try? VNImageRequestHandler(cgImage:image).perform([ocr])
        for box in (ocr.results ?? []).prefix(36) {
            guard let line = box.topCandidates(1).first?.string, !Policy.sensitive(line) else { continue }
            result.append(Landmark(name:String(line.prefix(60)),x:Int(box.boundingBox.midX*1000),y:Int((1-box.boundingBox.midY)*1000)))
        }
        return result
    }
}
