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
    @Published var target: Target?
    @Published var destinations: [Target] = []
    @Published private(set) var stage = 0
    @Published private(set) var pixels: VisualFrame?
    @Published private(set) var activeTarget: Target?
    private var route = [Target]()
    var nextTarget: Target? { route.indices.contains(stage + 1) ? route[stage + 1] : nil }
    var carriedText: String? { runtime.transfer }
    @Published var draft = ""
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
    private var revision = UUID()
    private var request = ""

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
        events.removeAll()
        goalPlan = nil
        steps = 0
        calls = 0
        phase = .ready
    }

    func start() {
        let command = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phase.active, !command.isEmpty else { return }
        clearLog()
        run = UUID()
        request = command
        do {
            guard command.utf8.count <= 4000 else { throw Problem("Shorten your request to 4,000 UTF-8 bytes.") }
            if live {
                guard !Policy.sensitive(command) else { throw Problem("Remove sensitive information from your request.") }
                try provider.validate()
                guard let target else { throw Problem("Select a running app first.") }
                let apps = [target] + destinations
                guard apps.count <= 4, apps.allSatisfy({ Policy.allowedApp($0.name) && $0.id > 0 && $0.id != ProcessInfo.processInfo.processIdentifier }),
                      !zip(apps,apps.dropFirst()).contains(where: { $0.id == $1.id }) else {
                    throw Problem("Use up to four stages with distinct adjacent, allowed applications.")
                }
                route = apps
                stage = 0
                activeTarget = target
                if apps.count > 1 { log("arrow.triangle.swap","Approved app order",apps.map(\.name).joined(separator:" → ")) }
                connection = provider
            } else {
                practice = try PracticePlanner(request: command, initial: note)
            }
            log("person.fill", "You", command)
            timer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
                self?.expire()
            }
            draft = ""
            proceed()
        } catch { fail(error) }
    }

    private func expire() {
        log("clock", "Five minute run limit reached")
        stop()
    }

    func readWindow(_ id: UUID, scope: ImageScope? = nil) {
        guard phase == .sharing, shareID == id, let scene, let selected, !readingImage else { return }
        if visualText != nil || pixels != nil {
            visualText = nil
            pixels = nil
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

    func share(_ id: UUID, excluding omitted: Set<Int> = [], includePixels: Bool = false) {
        guard phase == .sharing, shareID == id, let scene, !readingImage else { return }
        guard pixels == nil || (includePixels && omitted.isEmpty) else {
            visionError = "Unchecking a control cannot hide its pixels. Remove the image or include all controls and confirm the picture."
            return
        }
        log("network", "Approved this observation", connection.destination)
        proceed(using: scene, visual: visualText, omitted: omitted, image:pixels)
    }

    func approve(_ id: UUID, confirmed: Bool = false) {
        guard phase == .reviewing, let review, id == review.id,
              review.risk != .consequential || confirmed else { return }
        log("checkmark.shield", "Approved", review.label)
        proceed(applying: review)
    }

    func pause() {
        guard phase.active, ![.paused, .pausing, .stopping].contains(phase) else { return }
        if phase == .applying {
            idleAfterApply = .paused
            phase = .pausing
            task?.cancel()
        } else {
            interrupt()
            phase = .paused
        }
        log("pause.fill", "Pause requested", "Resume checks the target and asks again before sharing.")
    }

    func resume() {
        guard phase == .paused else { return }
        log("play.fill", "Resumed")
        proceed()
    }

    func stop(rejected: Bool = false) {
        guard phase.active, phase != .stopping else { return }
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
        scene = nil
    }

    private func finish(_ end: Phase) {
        interrupt()
        phase = end
        let id = run
        Task { [desktop] in await desktop.forget(id) }
        runtime = Runtime()
        connection = Provider()
        activeTarget = nil
        route = []
        stage = 0
        practice = nil
        request = ""
        timer?.cancel()
        timer = nil
        idleAfterApply = nil
    }

    private func fail(_ error: Error) {
        log("exclamationmark.triangle.fill", "Couldn’t continue", (error as? Problem)?.message ?? "Provider request failed. Check connectivity and endpoint settings.")
        if steps == 0 && draft.isEmpty { draft = request }
        finish(.failed)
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

    // Retry only reads, never replay an ambiguous write.
    private func observeSettled(_ target: Target) async throws -> SceneState {
        for attempt in 0...2 {
            try Task.checkCancellation()
            do {
                let view = try await desktop.observe(target, run: run)
                if runtime.pending?.scene != view || attempt == 2 { return view }
            } catch is TemporaryRead {
                if attempt == 2 { throw Problem("No accessible window after three attempts.") }
            }
            try await Task.sleep(for: .milliseconds(240))
        }
        throw Problem("Observation failed.")
    }

    private func proceed(using shared: SceneState? = nil, visual: String? = nil, omitted: Set<Int> = [], image: VisualFrame? = nil, applying approved: Review? = nil) {
        interrupt()
        let token = revision
        phase = approved != nil ? .applying : (shared != nil ? .planning : .observing)
        task = Task {
            do {
                if let approved {
                    let change = approved.proposal
                    try Task.checkCancellation()
                    if change.operation == .handoff {
                        try await switchStage(approved)
                    } else if let selected {
                        try await desktop.apply(change, target: selected, run: run, expected: approved.scene)
                    } else { note = try note.applying(change) }
                    // Record acceptance even if Pause arrived while macOS was doing the work.
                    steps += 1
                    if change.operation != .handoff {
                        runtime.record(approved)
                        log("cursorarrow.click", selected == nil ? "Updated practice note" : "Accepted · awaiting verification", approved.label)
                    }
                    if idleAfterApply != nil { settleInterruption(); return }
                    phase = .observing
                    try await Task.sleep(nanoseconds: delay)
                }
                try Task.checkCancellation()
                let snapshot: SceneState
                if let shared { snapshot = shared }
                else {
                    if let selected {
                        snapshot = try await observeSettled(selected)
                    }
                    else {
                        try await Task.sleep(nanoseconds: delay / 2)
                        snapshot = note.scene
                    }
                    try Task.checkCancellation()
                    if let result = runtime.reconcile(snapshot,request:request) {
                        log(result.verified ? "checkmark.circle" : "eye",result.message)
                        if selected != nil && result.uncertainWrite {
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
                    log("eye", "Observed \(snapshot.window.isEmpty ? snapshot.app : snapshot.window)",
                        "\(snapshot.controls.count) controls" + (snapshot.truncated ? " · Partial view" : ""))
                    if selected != nil {
                        guard calls < Self.callLimit else { throw Problem("Model call limit reached.") }
                        shareID = UUID()
                        phase = .sharing
                        return
                    }
                }
                phase = .planning
                let proposal: Proposal
                if let practice {
                    try await Task.sleep(nanoseconds: delay)
                    proposal = try practice.next(in: snapshot)
                } else {
                    guard calls < Self.callLimit else { throw Problem("Model call limit reached.") }
                    calls += 1
                    let input = runtime.input(request:request,snapshot:snapshot,plan:goalPlan,visual:visual,omitted:omitted,next:nextTarget,image:image)
                    proposal = try await plan(input, connection)
                }
                try Task.checkCancellation()
                guard let item = try proposal.validate(in: snapshot,next:nextTarget) else {
                    log("text.bubble", selected == nil ? "Checked the note" : "Model response", proposal.summary)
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
                review = try runtime.review(proposal,item:item,scene:snapshot,live:selected != nil)
                phase = .reviewing
            } catch {
                guard token == revision else { return }
                if idleAfterApply != nil {
                    if error is CancellationError {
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
