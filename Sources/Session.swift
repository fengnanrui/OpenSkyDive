import SwiftUI

enum Phase: String {
    case ready = "Ready", observing = "Observing", sharing = "Review access", planning = "Planning"
    case reviewing = "Review action", applying = "Applying", paused = "Paused"
    case blocked = "Blocked", needsInput = "Needs input", unverified = "Unverified", pausing = "Pausing", stopping = "Stopping"
    case delivered = "Write verified"
    case finished = "Verified", stopped = "Stopped", failed = "Needs attention"

    var active: Bool {
        switch self {
        case .ready, .finished, .delivered, .stopped, .failed, .blocked, .needsInput, .unverified: return false
        default: return true
        }
    }
}

enum ActionPace: String, CaseIterable {
    case deliberate = "Deliberate", balanced = "Balanced", fast = "Fast"

    var delay: Duration {
        switch self {
        case .deliberate: return .milliseconds(1400)
        case .balanced: return .milliseconds(650)
        case .fast: return .milliseconds(300)
        }
    }
}

struct Event: Identifiable {
    let id = UUID()
    let time = Date()
    let symbol: String
    let title: String
    let detail: String
}

struct Review: Identifiable {
    let id = UUID()
    let risk: Risk
    let proposal: Proposal
    let item: Control
    let scene: SceneState

    var label: String {
        let name = item.label.isEmpty ? item.role : item.label
        if proposal.operation == .handoff { return "Switch to “\(name)”" }
        return "\(proposal.operation.title) “\(name)” · #\(item.id)"
    }
}

@MainActor
final class Session: ObservableObject {
    @Published var hotKeysReady = false
    @Published var live = false
    @Published var provider = Provider()
    @Published var savedAPI = false
    @Published var keychainIssue = ""
    @Published var target: Target?
    @Published var pace = ActionPace.balanced
    @Published var extended = false
    @Published var extendedMinutes = 60
    @Published private(set) var minutes = 5
    @Published private(set) var longRun = false
    var maxSteps: Int { longRun ? Runtime.extendedActions : Self.limit }
    var maxCalls: Int { longRun ? Runtime.extendedCalls : Self.callLimit }
    @Published private(set) var started: Date?
    @Published var webMode = false
    @Published var address = ""
    private lazy var workspaceBrowser = WebDesk()
    lazy var researchBrowser = WebDesk()
    private(set) var researching = false
    private var edge:EdgeTab?
    private var edgeStart:URL?
    private var edgeTarget:Target?
    var usingEdge:Bool { edge != nil || edgeStart != nil }
    private var edgeOrigin:String?
    private var edgeSingleShare = false
    var nearSpeech=false
    var supportsLiveTalk:Bool { live && !browser.manual }
    var isolatedResearch = false
    var browser: WebDesk { researching ? researchBrowser : workspaceBrowser }
    @Published private(set) var dropPair: DropPair?
    @Published private(set) var dropWindows = [DropWindow]()
    private var webRun = false
    @Published private(set) var automatic = false
    private var authorizedWindow: String?
    private var authorizedPage: UUID?
    private var previewPage: UUID?
    var canContinueLocally: Bool {
        connection.local && (webRun || selected != nil) && !navigationRun && nextTarget == nil &&
        pixels == nil && visualText == nil && !readingImage && scene?.window.isEmpty == false &&
        scene?.window != "[private window]" && (webRun || scene?.truncated == false)
    }
    @Published var navigate = false
    @Published var appChoices = [AppChoice]()
    private(set) var directOpen: DirectOpen?
    private(set) var needsAccess = false
    private var chooseFirstApp = false
    enum Entry { case workspace, typed, spoken }
    private var entry: Entry = .workspace
    private var activity: DesktopActivity?
    var foreground: Target?
    var presentCue: ((ScreenCommand, CGRect?, Target?) -> Bool)?
    var presentStroke: (([CGPoint],Int)->Bool)?
    private var screenCommand: ScreenCommand?
    var startingFromRequest: Bool { live && !webMode && target == nil && !navigate }
    @Published private(set) var reviewFrame: VisualFrame?
    private var allowedApps = [AppChoice]()
    private var navigationRun = false
    var launchPath: String? {
        guard let review, review.proposal.operation == .openApp, allowedApps.indices.contains(review.item.id - 1000) else { return nil }
        return allowedApps[review.item.id - 1000].url.path
    }
    @Published var destinations: [Target] = []
    @Published private(set) var stage = 0
    @Published private(set) var pixels: VisualFrame?
    @Published private(set) var activeTarget: Target?
    private var route = [Target]()
    var nextTarget: Target? { route.indices.contains(stage + 1) ? route[stage + 1] : nil }
    var carriedText: String? { runtime.transfer }
    @Published var draft = ""
    private enum Editor { case demo, apps, web }
    private var drafts = [Editor:String]()

    /// Keep rehearsal text and website instructions out of the live app editor.
    func switchWorkspace(live:Bool, web:Bool) {
        guard !phase.active || phase == .stopping, self.live != live || webMode != web else { return }
        let old: Editor = self.live ? (webMode ? .web : .apps) : .demo
        let next: Editor = live ? (web ? .web : .apps) : .demo
        if old != next {
            drafts[old] = draft
            draft = drafts.removeValue(forKey:next) ?? ""
        }
        clearLog()
        self.live = live
        webMode = web
    }
    @Published private(set) var answer = ""
    @Published private(set) var question = ""
    var taskText: String { request }
    var caption: String {
        if !question.isEmpty { return question }
        if !answer.isEmpty { return answer }
        if let directOpen, phase == .reviewing { return "Review in OpenSkyDive · " + directOpen.app.name }
        if let review { return review.label }
        if phase == .paused { return "Paused · type or dictate a correction." }
        return events.last?.title ?? phase.rawValue
    }
    /// A correction remains scoped to this task. Edge resume also checks the
    /// tab and origin before allowing any subsequent model input.
    func redirect(_ words:String, continueLocal:Bool = false, entry:Entry = .workspace) throws {
        let update = words.trimmingCharacters(in:.whitespacesAndNewlines)
        let context = question.isEmpty ? "" : "\nPrevious model question (context only): " + String(reflecting:question)
        let revised = request + context + "\nUser update (overrides earlier instructions): " + update
        guard live, phase == .paused, !(webRun && browser.manual), !update.isEmpty, !Policy.sensitive(revised), revised.utf8.count <= 4000 else {
            throw Problem("Pause first. Use a short reply without private data.")
        }
        if directOpen != nil || screenCommand != nil {
            // A correction cannot inherit an old destination or its approval.
            finish(.stopped)
            draft = update
            start(entry:entry)
            return
        }
        automatic = continueLocal && connection.local && authorizedWindow != nil
        request = revised
        userIntent += "\n"+update
        question = ""
        goalPlan = nil
        log("bubble.left","You · correction",update)
        resume()
    }
    @Published private(set) var phase = Phase.ready
    @Published private(set) var events = [Event]()
    @Published private(set) var review: Review?
    @Published private(set) var scene: SceneState?
    @Published private(set) var note = Note()
    @Published private(set) var steps = 0
    @Published private(set) var shareID = UUID()
    @Published private(set) var calls = 0
    static let limit = Runtime.actionLimit
    static let callLimit = Runtime.callLimit
    private var timer: Task<Void, Never>?
    private var idleAfterApply: Phase?
    @Published private(set) var goalPlan: String?
    @Published private(set) var visualText: String?
    @Published private(set) var readingImage = false
    @Published private(set) var visionError: String?
    private var scan: Task<Void,Never>?
    private var runtime = Runtime()


    private let desktop: any WindowDriver
    typealias Plan = (PlannerAPI.Input, Provider) async throws -> Proposal
    private let plan: Plan
    private var task: Task<Void, Never>?
    private var run = UUID()
    var taskID:UUID {run}
    private(set) var revision = UUID()
    private var request = ""
    // Model questions are context for the planner, never a user grant.
    private var userIntent = ""

    private var practice: PracticePlanner?
    private var selected: Target? { activeTarget }
    private var connection = Provider()

    private let delay: UInt64

    init(delay: UInt64 = 480_000_000, desktop: any WindowDriver = Desktop(),
         plan: @escaping Plan = PlannerAPI.next) {
        self.delay = delay
        self.desktop = desktop
        self.plan = plan
    }

    private func log(_ symbol: String, _ title: String, _ detail: String = "") {
        events.append(Event(symbol: symbol, title: title, detail: detail))
    }

    func clearLog() {
        guard !phase.active else { return }
        needsAccess = false
        events.removeAll()
        answer = ""
        question = ""
        goalPlan = nil
        steps = 0
        started = nil
        longRun = false
        calls = 0
        phase = .ready
    }

    func start(entry:Entry = .workspace, since baseline:DesktopActivity? = nil) {
        let command = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phase.active, !command.isEmpty else { return }
        clearLog()
        run = UUID()
        request = command
        userIntent = command
        // Only the compact command bar supplies an immediate user intent.
        // Explicit workspace selection, demo and web keep their review flow.
        self.entry = startingFromRequest && destinations.isEmpty ? entry : .workspace
        activity = self.entry != .workspace ? (baseline ?? DesktopActivity()) : nil
        longRun = live && provider.local && extended
        minutes = longRun ? (extendedMinutes == 75 ? 75 : 60) : 5
        runtime = Runtime(extended:longRun)
        started = Date()
        do {
            guard command.utf8.count <= 4000 else { throw Problem("Shorten your request to 4,000 UTF-8 bytes.") }
            if live {
                guard !Policy.sensitive(command) else { throw Problem("Remove sensitive information from your request.") }
                connection = provider
                webRun = webMode
                let address = EdgeKind.address(command)
                let currentEdge = foreground.flatMap { NSRunningApplication(processIdentifier:$0.id) }?.bundleIdentifier == EdgeTab.bundle
                if self.entry != .workspace, !workspaceBrowser.manual, !isolatedResearch,
                   address != nil || (EdgeKind.current(command) && (currentEdge || command.localizedCaseInsensitiveContains("edge"))) {
                    guard Access.granted else {
                        needsAccess = true
                        throw Problem("Allow Accessibility to use the current Edge tab.")
                    }
                    try connection.validate()
                    if let address { edgeStart=address }
                    else {
                        guard let foreground,let app=NSRunningApplication(processIdentifier:foreground.id),
                              app.bundleIdentifier==EdgeTab.bundle,app.launchDate==foreground.launched else {
                            throw Problem("Bring the Edge tab to the front, then call OpenSkyDive again.")
                        }
                        edgeTarget=foreground
                        edge=EdgeTab(foreground,request:command)
                    }
                    log("globe","Microsoft Edge · " + connection.display,address?.absoluteString ?? "Current tab")
                } else if isolatedResearch, self.entry != .workspace, !workspaceBrowser.manual, let url = PublicWebTask.start(command) {
                    try connection.validate()
                    researching = true
                    webRun = true
                    try browser.open(url.absoluteString,research:true)
                    log("globe","Public web · " + connection.display,url.absoluteString)
                } else if webRun {
                    try provider.validate()
                    guard !browser.manual else { throw Problem("Finish private sign-in first.") }
                    guard browser.ready else { throw Problem("Open a web workspace and wait for it to load.") }
                } else {
                    if startingFromRequest, let local = ScreenCommand.read(command), let presentCue {
                        if !local.usesWindow {
                            guard presentCue(local,nil,nil) else { throw Problem("No available display.") }
                            log("pencil.tip",local == .clear ? "Annotations cleared" : local == .pen ? "Draw on screen · Esc to finish" : "Screen annotation updated")
                            draft = ""
                            finish(.finished)
                            return
                        }
                        guard foreground != nil else { throw Problem("Bring the window you mean to the front, then call OpenSkyDive again.") }
                        screenCommand = local
                    }
                    // Resolve "this window" once. Later focus changes never
                    // redirect an in-flight action into a different app.
                    let here = command.range(of:#"(?i)((?:这个|当前)(?:窗口|应用|网页|页面|标签页)|往[上下](?:滚动|翻)|(?:this|current) (?:window|app|page|tab)|^scroll (?:up|down)\b)"#,options:.regularExpression) != nil
                    let first = startingFromRequest && (here || screenCommand != nil) ? foreground : target
                    if startingFromRequest && here && first == nil {
                        throw Problem("Bring the window you mean to the front, then call OpenSkyDive again.")
                    }
                    chooseFirstApp = startingFromRequest && first == nil
                    navigationRun = navigate || chooseFirstApp
                    allowedApps = chooseFirstApp ? AppChoice.suggested() : (navigate ? appChoices : [])
                    let browser = self.entry == .workspace ? nil : DirectOpen.frontBrowser(foreground,apps:allowedApps)
                    if chooseFirstApp, let launch = DirectOpen.match(command,apps:allowedApps,browser:browser) {
                        if launch.search?.fillOnly == true && !Access.granted {
                            needsAccess = true
                            log("hand.raised","需要辅助功能权限","仅填写搜索框需要读取并确认输入位置。草稿已保留。")
                            finish(.needsInput)
                            return
                        }
                        directOpen = launch
                        allowedApps = [launch.app]
                        longRun = false
                        minutes = 5
                    } else {
                        // Never send a failed browser parse to the app chooser.
                        // Opening a browser alone would expose the unrelated last tab.
                        if chooseFirstApp, self.entry != .workspace, !DirectOpen.followUp(command),
                           DirectOpen.mentionsWebTask(command) {
                            let zh = command.range(of:#"\p{Han}"#,options:.regularExpression) != nil
                            log("magnifyingglass",zh ? "没能确定要打开的网页" : "Could not identify the destination",
                                zh ? "请写明浏览器、网站和要做的事，例如「用 Edge 在 YouTube 搜索 测试」。" :
                                     "Try “Open Edge and visit YouTube and search for cats”.")
                            finish(.needsInput)
                            return
                        }
                        if desktop is Desktop, !Access.granted {
                            needsAccess = true
                            log("hand.raised","Window control needs Accessibility",
                                "You can still open a named app or HTTPS address directly. To read or operate a window, review Accessibility in Setup. Your draft is saved here.")
                            finish(.needsInput)
                            return
                        }
                        guard first != nil || !allowedApps.isEmpty else {
                            log("app","No apps available","Add an application to the navigation list or select a running app. Your request is still in the editor.")
                            finish(.needsInput)
                            return
                        }
                        if screenCommand == nil && !(chooseFirstApp && self.entry != .workspace && DirectOpen.followUp(command)) {
                            try provider.validate()
                        }
                    }
                    let apps = [first].compactMap { $0 } + (navigate ? [] : destinations)
                    guard apps.count <= 4, apps.allSatisfy({ Policy.allowedApp($0.name) && $0.id > 0 && $0.id != ProcessInfo.processInfo.processIdentifier }),
                          !zip(apps,apps.dropFirst()).contains(where: { $0.id == $1.id }) else {
                        throw Problem("Use up to four stages with distinct adjacent, allowed applications.")
                    }
                    route = apps
                    stage = 0
                    activeTarget = first
                    if apps.count > 1 { log("arrow.triangle.swap","Approved app order",apps.map(\.name).joined(separator:" → ")) }
                }
            } else {
                practice = try PracticePlanner(request: command, initial: note)
            }
            log("person.fill", "You", command)
            if longRun { log("clock","Extended · \(minutes) minutes", "\(maxSteps) actions · \(maxCalls) local calls. Pause or stop at any time.") }
            let deadline = ContinuousClock.now.advanced(by:.seconds(minutes * 60))
            let current = run
            timer = Task { [weak self] in
                do { try await ContinuousClock().sleep(until:deadline) } catch { return }
                guard self?.run == current, !Task.isCancelled else { return }
                self?.expire()
            }
            draft = ""
            proceed()
        } catch { fail(error) }
    }

    private func expire() {
        log("clock", "Run time limit reached")
        stop()
    }

    func inspectDrop(_ id:UUID,to window:DropWindow? = nil) {
        guard phase == .sharing, id == shareID, connection.local, let selected, let scene, !readingImage else { return }
        let receiver = nextTarget ?? selected
        guard window == nil || dropWindows.contains(where:{ $0.id == window?.id && $0.target == receiver }) else { return }
        visionError = nil
        readingImage = true
        scan = Task {
            do {
                if let window {
                    let pair = try await DropPair.capture(selected,scene:scene,to:window)
                    try Task.checkCancellation()
                    dropPair = pair
                    pixels = pair.source
                    shareID = UUID()
                } else {
                    let list = try await DropWindow.list(receiver,excluding:scene)
                    try Task.checkCancellation()
                    dropWindows = list
                    if list.isEmpty { visionError = "No other visible titled window. Arrange two windows or add a next app." }
                }
            } catch {
                if Task.isCancelled { return }
                visionError = (error as? Problem)?.message ?? "Cannot inspect those windows."
            }
            readingImage = false
        }
    }

    func planDrop(_ id:UUID) {
        guard phase == .sharing, id == shareID, connection.local, let pair = dropPair, let scene,
              !readingImage, calls < maxCalls else { return }
        phase = .planning
        calls += 1
        log("arrow.right","Local drag planning",scene.window+" → "+pair.window.name)
        task = Task {
            do {
                let p = try await pair.plan(request)
                try Task.checkCancellation()
                reviewFrame = pair.source
                review = try runtime.review(p,item:pair.item(p),scene:scene,live:true)
                phase = .reviewing
            } catch {
                if !Task.isCancelled { fail(error) }
            }
        }
    }

    func readWindow(_ id: UUID, scope: ImageScope? = nil) {
        guard phase == .sharing, shareID == id, let scene, let selected, !readingImage else { return }
        if visualText != nil || pixels != nil {
            visualText = nil
            pixels = nil
            dropPair = nil
            shareID = UUID()
            return
        }
        guard scope != .display || connection.local else {
            visionError = "Full-display analysis is on-device only."
            return
        }
        readingImage = true
        visionError = nil
        scan = Task {
            do {
                if let scope {
                    let frame = try await WindowVision.capture(target:selected,scene:scene,scope:scope)
                    try Task.checkCancellation()
                    pixels = frame
                } else {
                    let text = try await WindowVision.read(target:selected,scene:scene)
                    try Task.checkCancellation()
                    visualText = text
                }
            } catch {
                if Task.isCancelled { return }
                visionError = (error as? Problem)?.message ?? "Capture or analysis failed. Check the selected window and permission."
            }
            readingImage = false
            shareID = UUID()
        }
    }

    func share(_ id: UUID, excluding omitted: Set<Int> = [], includePixels: Bool = false, pointer: Bool = false, continuous: Bool = false) {
        guard phase == .sharing, shareID == id, let scene, !readingImage else { return }
        guard dropPair == nil else { return }
        if webRun && (previewPage != browser.scope || !browser.ready || browser.manual) {
            pause()
            log("pause.circle","Page changed. Resume to inspect again.")
            return
        }
        guard pixels == nil || (includePixels && omitted.isEmpty) else {
            visionError = "Unchecking a control cannot hide its pixels. Remove the image or include all controls and confirm the picture."
            return
        }
        guard !pointer || (includePixels && pixels?.scope == .window && nextTarget == nil) else {
            visionError = "Pointer planning requires a single-window image at the action stage."
            return
        }
        if continuous {
            let canvas = usingEdge && includePixels && pixels != nil && scene.controls.first?.edge == .canvas
            guard (canContinueLocally || researching || usingEdge), omitted.isEmpty,
                  canvas || (!pointer && !includePixels) else {
                visionError = "Continuous mode needs a local observation, an Edge tab or an isolated public page."
                return
            }
            automatic = true
            authorizedWindow = scene.window
            authorizedPage = webRun ? browser.scope : nil
            log("play.circle",usingEdge ? "Continuous · selected Edge tab" : researching ? "Continuous · public pages only" : "Continuous · local controls only",scene.app + " / " + scene.window)
        }
        if usingEdge {
            activity=DesktopActivity()
            edgeSingleShare = !continuous
            if !continuous { automatic=false; authorizedWindow=nil }
        }
        log("network", "Approved this observation", connection.destination)
        proceed(using: scene, visual: visualText, omitted: omitted, image:pixels, pointer:pointer)
    }

    func adjustPointer(_ id: UUID, points: [Int]) -> Bool {
        guard phase == .reviewing, let review, review.id == id, let frame = reviewFrame else { return false }
        var change = review.proposal
        change.points = points
        let candidate = dropPair.map { try? $0.item(change) } ?? (try? change.validate(in:review.scene,image:frame))
        guard let item = candidate,
              let adjusted = try? runtime.review(change,item:item,scene:review.scene,live:true) else { return false }
        self.review = adjusted
        log("scope","Updated pointer path",points.description)
        return true
    }

    func approve(_ id: UUID, confirmed: Bool = false) {
        guard phase == .reviewing, let review, id == review.id,
              review.risk != .consequential || confirmed else { return }
        log("checkmark.shield", "Approved", review.label)
        if review.proposal.operation == .openApp || usingEdge { activity = DesktopActivity() }
        proceed(applying: review)
    }

    func pause() {
        guard phase.active, ![.paused, .pausing, .stopping].contains(phase) else { return }
        entry = .workspace
        activity = nil
        automatic = false
        if phase == .applying {
            idleAfterApply = .paused
            phase = .pausing
            task?.cancel()
        } else {
            interrupt()
            phase = .paused
        }
        log("pause.fill", "Pause requested", usingEdge ? "Resume checks the Edge tab and its site permission." :
            "Resume checks the target and asks again before sharing.")
    }

    func signIn() {
        guard !phase.active || webRun else { return }
        if phase.active { pause() }
        browser.beginSignIn()
    }

    func resume() {
        guard phase == .paused, !webRun || !browser.manual else { return }
        question = ""
        if usingEdge {
            activity=DesktopActivity()
            // A deliberate resume can reuse the configured site grant. The
            // driver still validates the pinned tab before returning any text.
            if !edgeSingleShare, let edgeOrigin,connection.local || authorizedWindow==edgeOrigin {
                automatic=true
                authorizedWindow=edgeOrigin
            }
        }
        log("play.fill", "Resumed")
        proceed()
    }

    func stop(rejected: Bool = false) {
        guard phase.active, phase != .stopping else { return }
        if directOpen != nil && (phase == .reviewing || phase == .paused) { draft = request }
        log("stop.fill", rejected ? "Declined and stopped" : "Stop requested", "Previous changes are kept.")
        if phase == .applying || phase == .pausing {
            idleAfterApply = .stopped
            phase = .stopping
            task?.cancel()
        } else { finish(.stopped) }
    }

    private func settleInterruption() {
        guard let end = idleAfterApply else { return }
        idleAfterApply = nil
        if end == .paused { interrupt(); phase = .paused }
        else { finish(end) }
    }

    private func interrupt() {
        revision = UUID()
        task?.cancel()
        task = nil
        scan?.cancel()
        scan = nil
        visualText = nil
        pixels = nil
        visionError = nil
        readingImage = false
        review = nil
        reviewFrame = nil
        dropPair = nil
        dropWindows = []
        scene = nil
    }

    private func finish(_ end: Phase) {
        interrupt()
        phase = end
        question = ""
        let id = run
        Task { [desktop] in await desktop.forget(id) }
        runtime = Runtime()
        connection = Provider()
        activeTarget = nil
        route = []
        allowedApps = []
        directOpen = nil
        screenCommand = nil
        chooseFirstApp = false
        entry = .workspace
        activity = nil
        webRun = false
        edge=nil
        edgeStart=nil
        edgeTarget=nil
        edgeOrigin=nil
        edgeSingleShare=false
        if researching {
            if end == .stopped || end == .failed || end == .blocked { researchBrowser.clear() }
            researching = false
        }
        automatic = false
        authorizedWindow = nil
        authorizedPage = nil
        navigationRun = false
        stage = 0
        practice = nil
        request = ""
        userIntent = ""
        timer?.cancel()
        timer = nil
        idleAfterApply = nil
    }

    private func fail(_ error: Error) {
        log("exclamationmark.triangle.fill", "Couldn’t continue", (error as? Problem)?.message ?? "Provider request failed. Check connectivity and endpoint settings.")
        if steps == 0 && draft.isEmpty { draft = request }
        finish(.failed)
    }

    private func returnToInput() {
        let zh = request.range(of:#"\p{Han}"#,options:.regularExpression) != nil
        log("hand.raised",zh ? "检测到新的输入，已让出控制" : "Input detected. Control returned to you.")
        if draft.isEmpty { draft = request }
        finish(.needsInput)
    }

    private func switchStage(_ approved: Review) async throws {
        guard let source = selected, let destination = nextTarget,
              try approved.proposal.validate(in:approved.scene,next:destination) == approved.item else {
            throw Problem("This handoff expired.")
        }
        let before = try await desktop.observe(source,run:run)
        guard before == approved.scene else { throw Problem("Source changed. Review a new observation.") }
        try Task.checkCancellation()
        let arrival = try await desktop.observe(destination,run:run)
        try Task.checkCancellation()
        let activate = Proposal(operation:.activate,target:0,summary:"Activate the approved destination")
        try await desktop.apply(activate,target:destination,run:run,expected:arrival)
        // Even if interrupted during activation, retain the actual stage reached.
        stage += 1
        activeTarget = destination
        runtime.switched(approved,to:destination)
        log("arrow.triangle.swap","Switched to " + destination.name,approved.proposal.text ?? "")
    }

    private func navigationScene(_ base: SceneState?) -> SceneState {
        let controls = allowedApps.enumerated().compactMap { index,app in
            app.running.contains(where:{ $0.processIdentifier == selected?.id }) ? nil : app.control(index:index)
        }
        return SceneState(app:base?.app ?? "App chooser", window:base?.window ?? "Allowed applications",
                          controls:controls + (base?.controls ?? []),truncated:base?.truncated ?? false,incompleteTree:base?.incompleteTree)
    }

    private func openApp(_ approved: Review) async throws {
        let index = approved.item.id - 1000
        guard navigationRun, allowedApps.indices.contains(index), approved.item == allowedApps[index].control(index:index)
        else { throw Problem("This app is outside the approved list.") }
        if let selected {
            let current = try await desktop.observe(selected,run:run)
            guard current == approved.scene.withoutApps else { throw Problem("Source changed. Check it before opening another app.") }
        }
        let destination = try await allowedApps[index].open(page:directOpen?.page,search:directOpen?.search)
        activeTarget = destination
        route = [destination]
        if chooseFirstApp {
            // Starting without a selected window grants no subsequent switches.
            navigationRun = false
            allowedApps = []
        }
        log("macwindow","Activated " + destination.name,"PID " + String(destination.id))
    }

    // Retry only reads, never replay an ambiguous write.
    private func observeSettled(_ target: Target) async throws -> SceneState {
        for attempt in 0...2 {
            try Task.checkCancellation()
            do {
                let view = try await desktop.observe(target, run: run)
                if runtime.pending?.scene.withoutApps != view || attempt == 2 { return view }
            } catch is TemporaryRead {
                if attempt == 2 { throw Problem("No accessible window after three attempts.") }
            }
            try await Task.sleep(for: .milliseconds(240))
        }
        throw Problem("Observation failed.")
    }

    private func proceed(using shared: SceneState? = nil, visual: String? = nil, omitted: Set<Int> = [], image: VisualFrame? = nil, pointer: Bool = false, applying approved: Review? = nil) {
        let approvedFrame = reviewFrame
        let approvedDrop = dropPair
        interrupt()
        let token = revision
        phase = approved != nil ? .applying : (shared != nil ? .planning : .observing)
        task = Task {
            // Yield promptly even while waiting for a slow model. Dispatch
            // also checks activity at the final accessibility call.
            let monitor:Task<Void,Never>? = usingEdge && shared != nil ? Task { [weak self = self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for:.milliseconds(120)) } catch { return }
                    guard let self, self.revision==token, self.phase == .planning else { return }
                    if self.activity?.changed == true {
                        self.question="Input detected. Check the Edge tab, then resume or give a correction."
                        self.pause()
                        return
                    }
                }
            } : nil
            defer { monitor?.cancel() }
            do {
                if let address=edgeStart,edge==nil {
                    guard let app=AppChoice.suggested().first(where:{$0.id==EdgeTab.bundle}) else {
                        throw Problem("Microsoft Edge is unavailable.")
                    }
                    guard activity?.changed != true else {throw EdgeInterruption()}
                    phase = .applying
                    let target=try await app.open(page:address)
                    try Task.checkCancellation()
                    edgeStart=nil
                    edgeTarget=target
                    edge=EdgeTab(target,startingURL:address,request:request)
                    phase = .observing
                }
                if entry != .workspace, chooseFirstApp, directOpen == nil, approved == nil,
                   calls == 0, DirectOpen.followUp(request) {
                    guard let foreground, let browser = DirectOpen.frontBrowser(foreground,apps:allowedApps),
                          let native = desktop as? Desktop, let site = await native.searchSite(in:foreground),
                          let launch = DirectOpen.match(request,apps:allowedApps,browser:browser,currentSite:site) else {
                        try Task.checkCancellation()
                        log("magnifyingglass","请指定搜索网站","例如「用 Edge 在 YouTube 搜索 测试」。未把关键词交给其他应用。")
                        draft = request
                        finish(.needsInput)
                        return
                    }
                    try Task.checkCancellation()
                    directOpen = launch
                    allowedApps = [launch.app]
                }
                if let launch = directOpen, approved == nil {
                    try Task.checkCancellation()
                    let snapshot = navigationScene(nil)
                    let action = Proposal(operation:.openApp,target:1000,summary:"Open " + launch.app.name)
                    guard let item = try action.validate(in:snapshot) else { throw Problem("Check the selected app.") }
                    let decision = try runtime.review(action,item:item,scene:snapshot,live:true)
                    if entry != .workspace && launch.handsFree {
                        guard activity?.receivedInput == false else { returnToInput(); return }
                        log(entry == .spoken ? "mic" : "keyboard","Opening " + launch.app.name,launch.page?.absoluteString ?? "")
                        proceed(applying:decision)
                        return
                    }
                    entry = .workspace
                    review = decision
                    phase = .reviewing
                    return
                }
                if let approved {
                    let change = approved.proposal
                    try Task.checkCancellation()
                    if change.operation == .dragAcross {
                        guard let pair = approvedDrop, let selected, let native = desktop as? Desktop else { throw Problem("Missing drag approval.") }
                        try await native.drop(approved,pair:pair,from:selected,run:run)
                        steps += 1
                        log("arrow.right","Drag dispatched · inspect the destination",pair.window.name)
                        finish(.unverified)
                        return
                    } else if let edge,change.operation.pointer {
                        guard let approvedFrame else {throw Problem("No chart is bound to this action.")}
                        try await edge.gesture(approved,picture:approvedFrame,activity:activity)
                        activity=DesktopActivity()
                        if change.operation != .hover {
                            steps+=1
                            log("eye","Gesture sent · check the chart before continuing")
                            if idleAfterApply != nil { settleInterruption(); return }
                            finish(.unverified)
                            return
                        }
                    } else if let edge {
                        try await edge.apply(approved,activity:activity)
                    } else if webRun {
                        try await browser.apply(approved)
                    } else if change.operation == .handoff {
                        try await switchStage(approved)
                    } else if change.operation == .openApp {
                        if entry != .workspace && directOpen?.handsFree == true && activity?.receivedInput == true {
                            returnToInput()
                            return
                        }
                        try await openApp(approved)
                        if let launch = directOpen {
                            steps += 1
                            if let search = launch.search, let selected, let native = desktop as? Desktop, let activity {
                                let zh = request.range(of:#"\p{Han}"#,options:.regularExpression) != nil
                                log("magnifyingglass",zh ? "正在核对网页和搜索框" : "Checking the page and search box",search.site.rawValue)
                                let verified = try await native.checkSearch(search,in:selected,activity:activity)
                                if verified {
                                    if search.fillOnly { steps += 1 }
                                    let title = search.fillOnly ? (zh ? "已填入搜索框，未提交" : "Filled the search box without submitting") :
                                        (zh ? "已核对搜索页和关键词" : "Verified the search page and query")
                                    log("checkmark.circle",title,search.site.rawValue + " · " + search.term)
                                    finish(.finished)
                                } else {
                                    log("eye",zh ? "未能核对搜索框" : "Could not verify the search box",
                                        zh ? "已向浏览器发出打开请求。请检查页面、焦点和辅助功能权限。未重复操作。" :
                                        "Sent the address to your browser. Check the page, focus and Accessibility. No retry was sent.")
                                    finish(.unverified)
                                }
                                return
                            }
                            if let page = launch.page {
                                log("arrow.up.forward.app","Address handed to " + launch.app.name,
                                    page.absoluteString + "\nCheck the page in the browser. OpenSkyDive did not read it.")
                                finish(.unverified)
                            } else {
                                log("checkmark.circle","Verified the active app",launch.app.name)
                                finish(.finished)
                            }
                            return
                        }
                    } else if change.operation.pointer {
                        guard let selected, let approvedFrame, let native = desktop as? Desktop else { throw Problem("Missing pointer approval.") }
                        try await native.gesture(approved,frame:approvedFrame,target:selected,run:run)
                    } else if let selected {
                        try await desktop.apply(change, target: selected, run: run, expected: approved.scene.withoutApps)
                    } else { note = try note.applying(change) }
                    // Record acceptance even if Pause arrived while macOS was doing the work.
                    steps += 1
                    if change.operation != .handoff {
                        runtime.record(approved,activated:change.operation == .openApp ? selected : nil)
                        log("cursorarrow.click", practice != nil ? "Updated practice note" : "Accepted · awaiting verification", approved.label)
                    }
                    if idleAfterApply != nil { settleInterruption(); return }
                    phase = .observing
                    try await Task.sleep(nanoseconds: delay)
                }
                try Task.checkCancellation()
                let snapshot: SceneState
                if let shared { snapshot = shared }
                else {
                    var edgeReceipt=false
                    if let edge {
                        guard activity?.changed != true else {throw EdgeInterruption()}
                        let observation=try await edge.observe(after:runtime.pending)
                        try Task.checkCancellation()
                        guard activity?.changed != true else {throw EdgeInterruption()}
                        edgeReceipt=observation.verified
                        edgeOrigin=observation.origin
                        snapshot=observation.scene
                        let chart=snapshot.controls.first?.edge == .canvas
                        if chart {
                            let crop=try await edge.picture()
                            try Task.checkCancellation()
                            guard activity?.changed != true else {throw EdgeInterruption()}
                            if let pending=runtime.pending,pending.proposal.operation == .hover {
                                try PointerPath(pending.proposal,frame:crop).requirePosition()
                                edgeReceipt=true
                            }
                            pixels=crop
                        }
                        if calls==0 && steps==0 && entry != .workspace &&
                            (connection.local || (observation.sites.isSubset(of:connection.trustedEdgeSites) && (!chart || connection.edgePictures))) {
                            automatic=true
                            authorizedWindow=snapshot.window
                        }
                    } else if webRun {
                        snapshot = try await browser.observe(waitForUpdates:longRun && automatic)
                    } else if let selected {
                        if navigationRun, let native = desktop as? Desktop { await native.allowWindows(run) }
                        let base = try await observeSettled(selected)
                        snapshot = navigationRun ? navigationScene(base) : base
                    } else if navigationRun {
                        snapshot = navigationScene(nil)
                    } else {
                        try await Task.sleep(nanoseconds: delay / 2)
                        snapshot = note.scene
                    }
                    try Task.checkCancellation()
                    let rebuilt = webRun && browser.hasRebuiltSelection(runtime.pending,in:snapshot)
                    let visit = edgeReceipt || (researching && browser.verifiedVisit(runtime.pending))
                    if researching && ((calls == 0 && steps == 0 && entry != .workspace &&
                        (connection.local || connection.allowPublicWeb)) || (automatic && visit)) {
                        automatic = true
                        authorizedPage = browser.scope
                        authorizedWindow = snapshot.window
                    }
                    if let result = runtime.reconcile(snapshot,request:request,observed:selected,rebuiltSelection:rebuilt,visited:visit) {
                        log(result.verified ? "checkmark.circle" : "eye",result.message)
                        if case .scroll = screenCommand {
                            finish(result.verified ? .finished : .unverified)
                            return
                        }
                        if automatic && !result.verified {
                            automatic = false
                            log("pause.circle","Check the result before continuing","No verified change.")
                        }
                        if practice == nil && result.uncertainWrite {
                            log("exclamationmark.triangle","Check the target before retrying", "Could not confirm the approved change on the original control.")
                            finish(.unverified)
                            return
                        }
                        if let transfer = runtime.transfer, nextTarget == nil, result.transferWritten {
                            log("checkmark.seal","Approved text read back in destination",transfer)
                            finish(.delivered)
                            return
                        }
                        if selected != nil && route.count == 1 && result.goalReached {
                            log("checkmark.seal", "Verified the requested field and value or state")
                            finish(.finished)
                            return
                        }
                    }
                    scene = snapshot
                    if let screenCommand, let selected {
                        guard selected == foreground, snapshot.window != "[private window]" else {
                            throw Problem("Window changed or private. Check the target and try again.")
                        }
                        switch screenCommand {
                        case .mark(let label):
                            let matches = snapshot.controls.filter {
                                $0.frame != nil && $0.label.localizedCaseInsensitiveCompare(label) == .orderedSame
                            }
                            guard matches.count == 1, let frame = matches.first?.frame,
                                  presentCue?(screenCommand,frame,selected) == true else {
                                throw Problem("Could not locate one visible control with that exact name.")
                            }
                            log("scope","Showing “" + label + "”",selected.name)
                            finish(.finished)
                            return
                        case .scroll(let direction):
                            if entry != .workspace && activity?.changed == true { returnToInput(); return }
                            let bars = snapshot.controls.filter { $0.scroll == true }
                            if bars.isEmpty, let native = desktop as? Desktop, let activity,
                               entry != .workspace, !activity.receivedInput {
                                phase = .applying
                                log("arrow.up.arrow.down","Scrolling in " + selected.name)
                                let moved = try await native.scrollPage(direction,target:selected,run:run,activity:activity)
                                steps += 1
                                log(moved ? "checkmark.circle" : "eye",moved ? "Scroll verified by readback" : "Scroll not verified", selected.name)
                                finish(moved ? .finished : .unverified)
                                return
                            }
                            guard bars.count == 1, let bar = bars.first, snapshot.incompleteTree != true else {
                                throw Problem("I need one unambiguous scroll area.")
                            }
                            let proposal = Proposal(operation:direction,target:bar.id,summary:"Scroll one step in " + selected.name)
                            let decision = try runtime.review(proposal,item:bar,scene:snapshot,live:true)
                            guard Policy.automatic(decision,web:false), activity?.receivedInput != true else {
                                review = decision
                                phase = .reviewing
                                return
                            }
                            log("arrow.up.arrow.down",proposal.summary)
                            proceed(applying:decision)
                            return
                        default: throw Problem("Unsupported window command.")
                        }
                    }
                    previewPage = webRun ? browser.scope : nil
                    log("eye", "Observed \(snapshot.window.isEmpty ? snapshot.app : snapshot.window)",
                        "\(snapshot.controls.count) controls" + (snapshot.truncated ? " · Partial view" : ""))
                    if automatic && (snapshot.window != authorizedWindow ||
                        (webRun ? browser.scope != authorizedPage : !usingEdge && snapshot.truncated)) {
                        automatic = false
                        log("pause.circle","Observation scope changed. Review again.")
                    }
                    if automatic {
                        try Task.checkCancellation()
                        proceed(using:snapshot,image:pixels,pointer:usingEdge && pixels != nil && !connection.local)
                        return
                    }
                    if selected != nil || navigationRun || webRun || usingEdge {
                        guard calls < maxCalls else { throw Problem("Model call limit reached.") }
                        shareID = UUID()
                        phase = .sharing
                        // A command bar request may use the local, scoped control
                        // list. Never infer permission for cloud, images,
                        // other documents or navigation outside this scope.
                        if entry != .workspace && connection.local && !navigate && !webRun && !usingEdge &&
                            (calls == 0 || (chooseFirstApp && calls == 1 && approved?.proposal.operation == .openApp)) {
                            if activity?.changed == true {
                                returnToInput()
                            } else if chooseFirstApp && selected == nil {
                                share(shareID)
                            } else {
                                entry = .workspace
                                // An incomplete tree is useful for local planning,
                                // but must never enable continuous dispatch.
                                if canContinueLocally { share(shareID,continuous:true) }
                                else if selected != nil, !snapshot.window.isEmpty, snapshot.window != "[private window]",
                                        snapshot.truncated, nextTarget == nil { share(shareID) }
                            }
                        }
                        return
                    }
                }
                phase = .planning
                let proposal: Proposal
                if let practice {
                    try await Task.sleep(nanoseconds: delay)
                    proposal = try practice.next(in: snapshot)
                } else {
                    guard calls < maxCalls else { throw Problem("Model call limit reached.") }
                    if let edge {
                        try await edge.check()
                        try Task.checkCancellation()
                        guard activity?.changed != true else {throw EdgeInterruption()}
                    }
                    calls += 1
                    var input = runtime.input(request:request,snapshot:snapshot,plan:goalPlan,visual:visual,omitted:omitted,next:nextTarget,image:image)
                    input.allowPointer = pointer ? true : nil
                    var next = try await plan(input, connection)
                    try Task.checkCancellation()
                    if let edge {
                        try await edge.check()
                        try Task.checkCancellation()
                        guard activity?.changed != true else {throw EdgeInterruption()}
                    }
                    if researching || usingEdge {
                        if let ids = next.evidence { runtime.remember(ids,from:input.scene) }
                        // Expose the selected link and observe it again before following it.
                        if (next.operation == .press && next.text == nil || usingEdge && next.operation == .replace), next.points == nil,
                           input.scene.controls.contains(where:{ $0.id == next.target && ($0.press || $0.replace) && $0.reveal == true }) {
                            next = Proposal(operation:.reveal,target:next.target,summary:next.summary,plan:next.plan)
                        }
                    }
                    proposal = next
                }
                try Task.checkCancellation()
                guard let item = try proposal.validate(in: snapshot,next:nextTarget,image:pointer ? image : nil) else {
                    if proposal.ink != nil {
                        guard let edge,let image,snapshot.controls.first?.edge == .canvas,let presentStroke else {
                            throw Problem("No chart available for the requested drawing.")
                        }
                        let fresh=try await edge.picture()
                        try Task.checkCancellation()
                        guard fresh.windowID==image.windowID,fresh.bounds==image.bounds,fresh.jpeg==image.jpeg,
                              activity?.changed != true else {throw Problem("The chart changed before drawing.")}
                        let (points,color)=try proposal.stroke(in:image,request:userIntent)
                        guard presentStroke(points,color) else { throw Problem("Cannot display this annotation.") }
                        log("pencil.tip","Chart annotated on screen")
                    }
                    log("text.bubble", practice != nil ? "Checked the note" : "Model response", proposal.summary)
                    if practice == nil && proposal.operation == .needsInput {
                        question = proposal.summary
                        pause()
                        return
                    }
                    if practice == nil { answer = proposal.summary }
                    finish(ResultCheck.end(proposal, practice: practice != nil))
                    return
                }
                guard !omitted.contains(item.id) else { throw Problem("Planner selected an excluded control.") }
                if let plan = proposal.plan, plan != goalPlan, !Policy.sensitive(plan) {
                    goalPlan = plan
                    log("list.number", "Plan", plan)
                }
                if proposal.operation == .replace && proposal.text == item.value {
                    log("eye", "Value already present. No duplicate write sent.")
                    finish(.unverified)
                    return
                }
                let decision = try runtime.review(proposal,item:item,scene:snapshot,live:practice == nil)
                if automatic && (usingEdge ? EdgeKind.permits(decision,request:userIntent) : Policy.automatic(decision,web:webRun)) {
                    log("forward","Auto · " + decision.label,proposal.summary)
                    if usingEdge, let frame=item.frame,item.reveal != true,let edgeTarget {
                        _ = presentCue?(.mark(item.label),frame,edgeTarget)
                    }
                    try await Task.sleep(for:pace.delay)
                    // Give an interruption time to reach SpeechAnalyzer. Sound
                    // alone never authorizes an action or changes the request.
                    for _ in 0..<20 where nearSpeech {
                        try await Task.sleep(for:.milliseconds(50))
                    }
                    try Task.checkCancellation()
                    if nearSpeech { pause();return }
                    if !webRun && !usingEdge && [CGEventType.leftMouseDown,.rightMouseDown,.keyDown,.scrollWheel,.mouseMoved].contains(where:{
                        CGEventSource.secondsSinceLastEventType(.hidSystemState,eventType:$0) < 0.6
                    }) {
                        log("hand.raised","Input detected · returning control")
                        pause()
                        return
                    }
                    if proposal.operation == .hover {reviewFrame=image}
                    proceed(applying:decision)
                    return
                }
                review = decision
                reviewFrame = proposal.operation.pointer ? image : nil
                phase = .reviewing
            } catch {
                guard token == revision else { return }
                if error is EdgeInterruption, idleAfterApply == nil {
                    question="Input detected. Check the Edge tab, then resume or give a correction."
                    interrupt()
                    entry = .workspace
                    automatic=false
                    phase = .paused
                    log("hand.raised","Edge paused · control returned to you")
                    return
                }
                if error is PageBusy && phase == .observing {
                    question = "The page is still busy. Resume when it’s ready to check the result."
                    pause()
                    return
                }
                if error is SignInRequired && phase == .observing {
                    if researching {
                        log("lock","Sign-in or private information detected. Public research stopped.")
                        finish(.blocked)
                        return
                    }
                    question = "Web access paused. Complete sign-in privately, return to the original site and review again."
                    signIn()
                    return
                }
                if idleAfterApply != nil {
                    if edgeStart != nil || (directOpen != nil && steps > 0) {
                        log("eye","Opening was already sent. Check the browser before trying again.")
                        finish(idleAfterApply == .stopped ? .stopped : .unverified)
                    } else if error is CancellationError {
                        log("xmark", "Cancelled before dispatch")
                        settleInterruption()
                    } else {
                        log("exclamationmark.triangle", "Action interrupted · check target before retrying")
                        finish(.unverified)
                    }
                } else if !Task.isCancelled { fail(error) }
            }
        }
    }
}
