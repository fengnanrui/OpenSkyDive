import Foundation

/// Per-run evidence. A model decision is never an execution receipt.
struct Runtime {
    static let actionLimit = 10
    static let callLimit = 14
    static let extendedActions = 100
    static let extendedCalls = 120
    let extended: Bool
    init(extended:Bool = false) { self.extended = extended }
    var maxActions: Int { extended ? Self.extendedActions : Self.actionLimit }
    var maxCalls: Int { extended ? Self.extendedCalls : Self.callLimit }
    private(set) var history = [Turn]()
    private var activatedApp: Target?
    private var accepted = [Review]()
    private(set) var pending: Review?
    private(set) var transfer: String?
    private var evidence = [String]()
    private var attempts = [(Review, Bool)]()

    mutating func remember(_ ids:[Int], from scene:SceneState) {
        for id in ids.prefix(32) {
            guard let row = scene.controls.first(where:{ $0.id == id && ($0.browsing || $0.edge != nil) }) else { continue }
            let fact = [row.label,row.value,row.path ?? ""].filter{ !$0.isEmpty }.joined(separator:" · ")
            guard !Policy.sensitive(fact) else { continue }
            let entry = "\(scene.window) — \(fact.prefix(300))"
            if !evidence.contains(entry) { evidence.append(entry) }
        }
        // Bound both many short labels and a few large, multilingual rows.
        while evidence.count>48 || evidence.reduce(0, { $0+$1.utf8.count })>12000 {
            evidence.removeFirst()
        }
    }

    mutating func switched(_ review: Review, to destination: Target) {
        attempts.removeAll()
        accepted.append(review)
        transfer = review.proposal.text
        history.append(Turn(operation:.handoff,label:review.scene.app + " → " + destination.name,
                            result:"Approved switch. See transfer for the reviewed data."))
    }

    mutating func record(_ review: Review, activated: Target? = nil) {
        activatedApp = activated
        accepted.append(review)
        pending = review
    }

    struct Outcome {
        let message: String
        let verified: Bool
        let goalReached: Bool
        let transferWritten: Bool
        let uncertainWrite: Bool
    }

    mutating func reconcile(_ scene: SceneState, request: String, observed: Target? = nil, rebuiltSelection: Bool = false, visited:Bool = false) -> Outcome? {
        guard let last = pending else { return nil }
        let verified: Bool
        if last.proposal.operation == .openApp {
            verified = activatedApp != nil && activatedApp == observed && scene.app == observed?.name
        } else if last.proposal.operation == .hover || last.item.edge != nil || (last.item.browsing && last.proposal.operation == .press) {
            verified = visited
        } else {
            verified = ResultCheck.verified(last, after:scene)
        }
        activatedApp = nil
        let changedSelect = rebuiltSelection && last.proposal.operation == .choose && last.item.role == "Web select"
        let result = changedSelect ? "Expected option visible on a rebuilt control · review again" :
            verified ? "\(last.proposal.operation.title) verified by readback" :
            (scene == last.scene ? "No visible change" : "View changed · effect unverified")
        history.append(Turn(operation:last.proposal.operation,label:last.label,result:result))
        pending = nil
        let op = last.proposal.operation
        attempts.append((last, verified))
        return Outcome(message:result, verified:verified,
                       goalReached:verified && ResultCheck.matchesGoal(request,last),
                       transferWritten:verified && op.writesText && last.proposal.text == transfer,
                       uncertainWrite:!verified && !changedSelect && (op.writesText || [.choose,.check,.uncheck,.setSlider].contains(op)))
    }

    func review(_ proposal: Proposal, item: Control, scene: SceneState, live: Bool) throws -> Review {
        guard accepted.count < maxActions else { throw Problem("Reached the \(maxActions)-action limit. Check the result before starting again.") }
        if accepted.contains(where: { $0.scene.sameView(as:scene) && $0.item.id == item.id && $0.item.label == item.label && $0.item.value == item.value &&
            $0.proposal.operation == proposal.operation && $0.proposal.text == proposal.text && $0.proposal.points == proposal.points }) {
            throw Problem("The same action was proposed on a previous view. Check the app before retrying.")
        }
        let risk = try live ? Policy.check(proposal,item,in:scene) : Risk.regular
        let candidate = Review(risk:risk,proposal:proposal,item:item,scene:scene)
        if cycles(candidate) {
            throw Problem("The same sequence repeated twice without a verified result. Check the target before retrying.")
        }
        return candidate
    }

    // Clocks, spinners, changing AX ids and layout shifts defeat exact-view
    // equality. Only compare consecutive *unverified* cycles. Scrolling through
    // a long page is expected to repeat, and doesn't have a stable recipient.
    private func cycles(_ candidate: Review) -> Bool {
        func equivalent(_ a: Review, _ b: Review) -> Bool {
            a.scene.app == b.scene.app && a.scene.window == b.scene.window &&
            a.proposal.operation == b.proposal.operation && a.proposal.text == b.proposal.text &&
            a.item.role == b.item.role && a.item.label == b.item.label &&
            a.item.value == b.item.value && a.item.checked == b.item.checked &&
            a.item.path == b.item.path && !a.item.label.isEmpty
        }
        guard [.press,.expand,.reveal,.focus,.activate].contains(candidate.proposal.operation) else { return false }
        for width in 1...4 where attempts.count >= 2 * width {
            let sequence = attempts.suffix(2 * width)
            guard let first = sequence.first, equivalent(first.0, candidate),
                  sequence.allSatisfy({ !$0.1 }) else { continue }
            if zip(sequence.prefix(width),sequence.suffix(width)).allSatisfy({ equivalent($0.0,$1.0) }) {
                return true
            }
        }
        return false
    }

    func input(request: String, snapshot: SceneState, plan: String?, visual: String?, omitted: Set<Int>, next:Target? = nil, image:VisualFrame? = nil) -> PlannerAPI.Input {
        let controls = snapshot.controls.filter { !omitted.contains($0.id) }.map { original in
            var item = original
            // Avoid transmitting absolute display positions. A path may repeat the
            // label of a parent control that the user excluded from this turn.
            item.region = image?.region(for:item.frame)
            item.frame = nil
            item.identity = nil
            if !omitted.isEmpty { item.path = nil }
            return item
        }
        let scene = SceneState(app:snapshot.app, window:snapshot.window, controls:controls,
                               truncated:snapshot.truncated || !omitted.isEmpty)
        // Keep the complete dispatch ledger for loop detection even when model context rolls over.
        var recent = history
        if extended && history.count > 8 {
            let prefix = history.dropLast(8)
            let counts = Dictionary(grouping:prefix,by:{ $0.operation.rawValue })
            let summary = counts.keys.sorted().map { "\($0) ×\(counts[$0]?.count ?? 0)" }.joined(separator:", ")
            recent = [Turn(operation:.unverified,label:"Earlier steps",
                           result:"\(prefix.count) earlier attempts (\(summary)). Verify the current state.")] + Array(history.suffix(8))
        }
        return PlannerAPI.Input(request:request,scene:scene,history:recent,plan:plan,visualText:visual,nextApp:next?.name,transfer:transfer,image:image,
                                savedEvidence:evidence.isEmpty ? nil : evidence)
    }
}
