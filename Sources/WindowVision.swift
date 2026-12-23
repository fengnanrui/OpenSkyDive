import AppKit
import ScreenCaptureKit
import Vision

enum ImageScope: String, Sendable { case window, display }

/// Pixels are never part of a Codable AX snapshot, a history turn or an event.
struct VisualFrame: Sendable {
    let jpeg: Data
    let bounds: CGRect
    let scope: ImageScope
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
            let tandem = list.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            filter = SCContentFilter(display:display,excludingApplications:tandem,exceptingWindows:[])
            area = display.frame
        }
        return try await render(filter:filter, area:area,scope:scope)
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
