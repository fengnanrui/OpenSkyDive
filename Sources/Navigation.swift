import AppKit

/// A local allowlist. The planner receives names and numeric handles only.
struct AppChoice: Equatable, Identifiable {
    let id: String
    let url: URL
    let name: String
    private let fileID: UInt64
    private let modified: Date

    init?(_ candidate: URL) {
        let path = candidate.standardizedFileURL.resolvingSymlinksInPath()
        guard path.isFileURL, path.pathExtension == "app",
              let bundle = Bundle(url:path), let identifier = bundle.bundleIdentifier,
              identifier != "local.tandem.mac", let executable = bundle.executableURL,
              executable.resolvingSymlinksInPath().path.hasPrefix(path.path + "/"),
              let attrs = try? FileManager.default.attributesOfItem(atPath:executable.path),
              let inode = attrs[.systemFileNumber] as? NSNumber,
              let date = attrs[.modificationDate] as? Date else { return nil }
        let display = path.deletingPathExtension().lastPathComponent
        guard Policy.allowedApp(display,bundle:identifier), !Policy.sensitive(display),
              !Policy.sensitive(identifier), display.count <= 100 else { return nil }
        id = identifier
        url = path
        name = display
        fileID = inode.uint64Value
        modified = date
    }

    static func suggested() -> [AppChoice] {
        ["com.apple.TextEdit","com.apple.Preview","com.apple.Safari","com.apple.calculator",
         "com.apple.Notes","com.apple.iCal","com.apple.Maps","com.apple.Dictionary"].compactMap {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier:$0),
                  url.path.hasPrefix("/System/Applications/") || url.path.hasPrefix("/Applications/"),
                  let choice = AppChoice(url), choice.id == $0 else { return nil }
            return choice
        }
    }

    var running: [NSRunningApplication] { NSRunningApplication.runningApplications(withBundleIdentifier:id) }

    func control(index: Int) -> Control {
        Control(id:1000+index,role:"Approved app",label:name,value:id,press:false,replace:false,openApp:true)
    }

    @MainActor func open() async throws -> Target {
        guard AppChoice(url) == self else { throw Problem("The approved app changed. Select it again.") }
        let instances = running
        guard instances.count <= 1, instances.allSatisfy({ $0.bundleURL?.resolvingSymlinksInPath() == url }) else {
            throw Problem("Ambiguous application. Pick an exact running process instead.")
        }
        try Task.checkCancellation()
        let config = NSWorkspace.OpenConfiguration()
        config.allowsRunningApplicationSubstitution = false
        config.activates = true
        let app: NSRunningApplication
        do { app = try await NSWorkspace.shared.openApplication(at:url, configuration:config) }
        catch { throw Problem("macOS could not open the selected app. Check it before trying again.") }
        for _ in 0..<40 {
            if app.isFinishedLaunching && app.isActive { break }
            if Task.isCancelled || app.isTerminated { break }
            try? await Task.sleep(for:.milliseconds(75))
        }
        guard app.isActive, !app.isTerminated, app.bundleIdentifier == id,
              app.bundleURL?.resolvingSymlinksInPath() == url,
              instances.first.map({ $0.processIdentifier == app.processIdentifier }) ?? true,
              let label = app.localizedName, Policy.allowedApp(label,bundle:id),
              let date = app.launchDate else { throw Problem("Could not verify the opened app. Inspect the foreground window.") }
        return Target(id:app.processIdentifier,name:label,launched:date)
    }
}

extension SceneState {
    var withoutApps: SceneState {
        SceneState(app:app,window:window,controls:controls.filter { $0.openApp != true },truncated:truncated)
    }
}
