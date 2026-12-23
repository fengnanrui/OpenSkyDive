import AppKit
@main enum PackagedFlow {
    @MainActor static func main() async throws {
        let apps = try WorkApps()
        defer { apps.close() }
        let preview = try await apps.open("com.apple.Preview",file:apps.graphic(0))
        let editor = try await apps.open("com.apple.TextEdit",file:apps.document("Draft"))
        let tandem = Process()
        tandem.executableURL = URL(fileURLWithPath:".build/Tandem.app/Contents/MacOS/Tandem")
        tandem.arguments = ["-ApplePersistenceIgnoreState","YES"]
        try tandem.run()
        defer { if tandem.isRunning { tandem.terminate() } }
        try await Task.sleep(for:.seconds(2))
        let test = Process()
        test.executableURL = URL(fileURLWithPath:".build/check/Packaged")
        test.arguments = [tandem.processIdentifier,preview.id,editor.id].map(String.init)
        try test.run()
        test.waitUntilExit()
        guard test.terminationStatus == 0 else { throw Problem("UI test failed at \(test.terminationStatus)") }
    }
}
