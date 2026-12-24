import AppKit
import ScreenCaptureKit

@main enum Display {
    @MainActor static func main() async throws {
        let apps = try WorkApps()
        defer { apps.close() }
        let source = try await apps.open("com.apple.Preview",file:apps.graphic(4))
        let list = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
        guard let window = list.windows.first(where: { $0.owningApplication?.processID == source.id && $0.title?.hasPrefix("OpenSkyDiveTrial") == true }),
              let display = list.displays.first(where: { $0.frame.contains(CGPoint(x:window.frame.midX,y:window.frame.midY)) }) else {
            throw Problem("Cannot isolate test window")
        }
        // Keep real display dimensions, showing only our project document. Never include other users' windows.
        let filter = SCContentFilter(display:display,including:[window])
        let picture = try await WindowVision.render(filter:filter,area:display.frame,scope:.display)
        let input = PlannerAPI.Input(request:"What are the two large colored geometric shapes in the image from left to right? Answer with both colors and shapes in English.",
                                     scene:SceneState(app:source.name,window:"Graphic",controls:[],truncated:false),
                                     history:[],image:picture)
        let answer = try await PlannerAPI.next(input,provider:Provider(local:true))
        print("Local display answer:",answer.summary)
        let summary = answer.summary.lowercased()
        guard let red = summary.range(of:"red circle"), let blue = summary.range(of:"blue square"),
              red.lowerBound < blue.lowerBound else { throw Problem("Unexpected visual answer") }
        do {
            _ = try PlannerAPI.request(for:input,provider:Provider())
            throw Problem("Full display incorrectly allowed for remote provider")
        } catch let e as Problem where e.message == "Full displays are local only." {}
        print("PASS isolated display capture, pixel-only reasoning, external display prohibition")
    }
}
