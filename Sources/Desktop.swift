import AppKit
import ApplicationServices

struct Target: Identifiable, Hashable {
    let id: pid_t
    let name: String
    let launched: Date?

    static func available() -> [Target] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  let name = app.localizedName else { return nil }
            return Target(id: app.processIdentifier, name: name, launched: app.launchDate)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

enum Access {
    static var granted: Bool { AXIsProcessTrusted() }
    static func request() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }
}

enum ControlPolicy {
    static func protected(role: String, subrole: String) -> Bool {
        let kind = (role + " " + subrole).lowercased()
        return kind.contains("secure") || kind.contains("password")
    }

    static func canReplace(role: String, current: String?) -> Bool {
        guard let current else { return false }
        return [kAXTextFieldRole, kAXTextAreaRole].contains(role) && current.count <= 400
    }
}

struct TemporaryRead: Error {}

protocol WindowDriver: Actor {
    func observe(_ target: Target, run: UUID) throws -> SceneState
    func apply(_ proposal: Proposal, target: Target, run: UUID, expected: SceneState) async throws
    func forget(_ run: UUID)
}

// AX calls can block on other applications. Serialize them away from the UI.
actor Desktop: WindowDriver {
    private struct Capture {
        let window: AXUIElement
        let scene: SceneState
        let elements: [Int: AXUIElement]
    }
    private var navigating = Set<UUID>()
    func allowWindows(_ run: UUID) { navigating.insert(run) }

    private var snapshots: [UUID: [Target: Capture]] = [:]

    func observe(_ target: Target, run: UUID) throws -> SceneState {
        let capture = try read(target,matching:snapshots[run]?[target],windows:navigating.contains(run))
        if let old = snapshots[run]?[target], !CFEqual(old.window, capture.window) {
            throw Problem("The selected window changed. Start a new request to use it.")
        }
        try Task.checkCancellation()
        snapshots[run,default:[:]][target] = capture
        return capture.scene
    }

    func forget(_ run: UUID) { snapshots.removeValue(forKey: run); navigating.remove(run) }

    func apply(_ proposal: Proposal, target: Target, run: UUID, expected: SceneState) async throws {
        guard let item = try proposal.validate(in: expected),
              let before = snapshots[run]?[target], before.scene == expected,
              let original = before.elements[item.id] else { throw Problem("This review expired.") }
        _ = try Policy.check(proposal, item, in: expected)
        let fresh: Capture
        do { fresh = try read(target,matching:before,windows:navigating.contains(run)) }
        catch is TemporaryRead { throw Problem("Cannot verify the target. Nothing dispatched.") }
        guard fresh.scene == expected, CFEqual(before.window, fresh.window),
              let element = fresh.elements[item.id], CFEqual(original, element) else {
            throw Problem("The window or control changed during review. No action taken. Start again.")
        }
        try Task.checkCancellation()
        let result: AXError
        switch proposal.operation {
        case .switchWindow:
            guard navigating.contains(run) else { throw Problem("Window navigation is off.") }
            let app = AXUIElementCreateApplication(target.id)
            try bringForward(app)
            guard string(element,kAXTitleAttribute) == item.label,
                  AXUIElementPerformAction(element,kAXRaiseAction as CFString) == .success else {
                throw Problem("Could not raise the selected window.")
            }
            if writable(element,kAXMainAttribute) {
                _ = AXUIElementSetAttributeValue(element,kAXMainAttribute as CFString,kCFBooleanTrue)
            }
            for _ in 0..<20 {
                if let active = attribute(app,kAXFocusedWindowAttribute), CFEqual(active,element),
                   attribute(app,kAXFrontmostAttribute) as? Bool == true {
                    let arrived = try read(target,matching:nil,windows:true)
                    guard CFEqual(arrived.window,element) else { break }
                    snapshots[run]?[target] = arrived
                    return
                }
                if Task.isCancelled { break }
                try? await Task.sleep(for:.milliseconds(50))
            }
            throw Problem("Window switch not confirmed. Check the app.")
        case .press, .check, .uncheck: result = AXUIElementPerformAction(element, kAXPressAction as CFString)
        case .focus:
            result = AXUIElementSetAttributeValue(element,kAXFocusedAttribute as CFString,kCFBooleanTrue)
        case .setSlider:
            guard let number = Double(proposal.text ?? "") else { throw Problem("Missing slider value.") }
            result = AXUIElementSetAttributeValue(element,kAXValueAttribute as CFString,NSNumber(value:number))
        case .replace, .append:
            guard let text = proposal.finalValue(for:item) else { throw Problem("Missing replacement.") }
            result = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, text as CFString)
        case .scrollDown, .scrollUp:
            guard let old = Double(item.value) else { throw Problem("Unreadable scroll position.") }
            let next = max(0, min(1, old + (proposal.operation == .scrollDown ? 0.2 : -0.2)))
            guard next != old else { throw Problem("Already at the scroll boundary.") }
            result = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, NSNumber(value:next))
        case .activate, .nextField, .previousField:
            guard let app = NSRunningApplication(processIdentifier:target.id), app.launchDate == target.launched else {
                throw Problem("App has closed.")
            }
            if proposal.operation == .activate {
                let process = AXUIElementCreateApplication(target.id)
                AXUIElementSetMessagingTimeout(process,0.3)
                func inFront() -> Bool { attribute(process,kAXFrontmostAttribute) as? Bool == true }
                if inFront() { return }
                var settable = DarwinBoolean(false)
                let supportsAX = AXUIElementIsAttributeSettable(process,kAXFrontmostAttribute as CFString,&settable) == .success && settable.boolValue
                try Task.checkCancellation()
                let submitted = supportsAX
                    ? AXUIElementSetAttributeValue(process,kAXFrontmostAttribute as CFString,kCFBooleanTrue) == .success
                    : app.activate(options: [])
                guard submitted else { throw Problem("macOS declined the app switch.") }
                for _ in 0..<15 {
                    if inFront() { return }
                    if Task.isCancelled { break }
                    try? await Task.sleep(for:.milliseconds(60))
                }
                throw Problem("Could not verify the foreground application. Check the target before retrying.")
            } else {
                guard attribute(element, kAXFocusedAttribute) as? Bool == true,
                      let down = CGEvent(keyboardEventSource:nil, virtualKey:48, keyDown:true),
                      let up = CGEvent(keyboardEventSource:nil, virtualKey:48, keyDown:false) else {
                    throw Problem("Tab requires the reviewed field to retain focus.")
                }
                down.flags = proposal.operation == .previousField ? .maskShift : []
                up.flags = down.flags
                try Task.checkCancellation()
                down.postToPid(target.id)
                up.postToPid(target.id)
            }
            return
        default: throw Problem("No action to perform.")
        }
        guard result == .success else {
            throw Problem("Accessibility returned \(result.rawValue). Check the app before retrying. The action may have taken effect.")
        }
    }

    private func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    private func string(_ element: AXUIElement, _ key: String) -> String {
        let value = attribute(element, key)
        return (value as? String) ?? (value as? NSNumber)?.stringValue ?? ""
    }

    private func bounds(_ element: AXUIElement) -> CGRect? {
        guard let pos = attribute(element, kAXPositionAttribute), let size = attribute(element, kAXSizeAttribute),
              CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        guard AXValueGetValue(pos as! AXValue,.cgPoint,&p), AXValueGetValue(size as! AXValue,.cgSize,&s),
              s.width > 0, s.height > 0, p.x.isFinite, p.y.isFinite, s.width.isFinite, s.height.isFinite else { return nil }
        return CGRect(origin:p,size:s).integral
    }

    private func safeToRead(_ element: AXUIElement, role:String) -> Bool {
        for name in [kAXSubroleAttribute, "AXProtectedContent"] {
            var result: CFTypeRef?
            switch AXUIElementCopyAttributeValue(element,name as CFString,&result) {
            case .success:
                if name == kAXSubroleAttribute {
                    guard let kind = result as? String, !ControlPolicy.protected(role:role,subrole:kind) else { return false }
                } else if (result as? Bool) != false { return false }
            case .attributeUnsupported, .noValue: continue
            default: return false
            }
        }
        return true
    }

    private func supportsPress(_ element: AXUIElement) -> Bool {
        var names: CFArray?
        return AXUIElementCopyActionNames(element, &names) == .success &&
            (names as? [String])?.contains(kAXPressAction) == true
    }

    private func editableAreaWithoutEnabled(_ element: AXUIElement, role: String, bundle: String?) -> Bool {
        // NSTextView in TextEdit advertises a settable AXValue but no AXEnabled.
        // Distinguish an unsupported attribute from false and transient AX failures.
        guard role == kAXTextAreaRole, bundle == "com.apple.TextEdit" else { return false }
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element,kAXEnabledAttribute as CFString,&value) == .attributeUnsupported
    }

    private func writable(_ element: AXUIElement, _ attribute: String = kAXValueAttribute) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success && settable.boolValue
    }

    private func read(_ target: Target, matching prior: Capture?, windows: Bool) throws -> Capture {
        guard Access.granted else { throw Problem("Accessibility access is required. Open Setup to review permissions.") }
        guard let running = NSRunningApplication(processIdentifier: target.id),
              !running.isTerminated, running.launchDate == target.launched,
              running.localizedName == target.name else { throw Problem("The selected app closed or restarted. Select it again.") }
        guard Policy.allowedApp(target.name, bundle: running.bundleIdentifier) else {
            throw Problem("This app is protected by local policy.")
        }
        let app = AXUIElementCreateApplication(target.id)
        AXUIElementSetMessagingTimeout(app, 0.3)
        guard let object = attribute(app, kAXFocusedWindowAttribute) ?? attribute(app, kAXMainWindowAttribute),
              CFGetTypeID(object) == AXUIElementGetTypeID() else {
            throw TemporaryRead()
        }
        let window = object as! AXUIElement
        let windowName = string(window, kAXTitleAttribute)
        let title = Policy.sensitive(windowName) ? "[private window]" : String(windowName.prefix(160))
        var controls = [Control]()
        var elements = [Int: AXUIElement]()
        let area = bounds(window)
        var stack: [(AXUIElement,String)] = [(window,"")]
        var visited = 0
        var truncated = false, incompleteTree = false
        let start = ProcessInfo.processInfo.systemUptime
        while let (element,parent) = stack.popLast() {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime - start < 5 else { throw Problem("The app is responding slowly. Try a simpler window.") }
            if controls.count >= 80 || visited >= 240 { truncated = true; incompleteTree = true; break }
            visited += 1
            AXUIElementSetMessagingTimeout(element, 0.25)
            var owner: pid_t = 0
            guard AXUIElementGetPid(element, &owner) == .success, owner == target.id else { continue }
            let role = string(element, kAXRoleAttribute)
            guard !role.isEmpty, !ControlPolicy.protected(role:role,subrole:""), safeToRead(element,role:role),
                  role == kAXScrollBarRole || (attribute(element,"AXHidden") as? Bool) != true else { continue }
            let frame = bounds(element)
            if let frame, let area, !frame.intersects(area) { continue }
            let editable = [kAXTextFieldRole, kAXTextAreaRole].contains(role)
            let enabled = attribute(element, kAXEnabledAttribute) as? Bool == true
            let label = [string(element, kAXTitleAttribute), string(element, kAXDescriptionAttribute),
                         string(element, kAXPlaceholderValueAttribute)].first { !$0.isEmpty } ?? ""
            guard !Policy.sensitive(label) else { continue }
            let rawValue = attribute(element, kAXValueAttribute)
            let value = (rawValue as? String) ?? (rawValue as? NSNumber)?.stringValue ?? ""
            guard !Policy.sensitive(value) else { continue }
            let clickable = role != kAXScrollBarRole && enabled && !editable && (!label.isEmpty || !value.isEmpty)
                && label.count <= 120 && value.count <= 400 && supportsPress(element)
            let press = clickable && role != kAXCheckBoxRole && role != kAXSliderRole
            let checked: Bool? = role == kAXCheckBoxRole && clickable && ["0","1"].contains(value) ? value == "1" : nil
            var limits: [Double]?
            if role == kAXSliderRole, enabled, !label.isEmpty, label.count <= 120, writable(element),
               let low = attribute(element,kAXMinValueAttribute) as? NSNumber,
               let high = attribute(element,kAXMaxValueAttribute) as? NSNumber,
               let current = Double(value), current.isFinite, low.doubleValue.isFinite, high.doubleValue.isFinite,
               low.doubleValue < high.doubleValue, low.doubleValue <= current, current <= high.doubleValue {
                limits = [low.doubleValue,high.doubleValue]
            }
            let replace = (enabled || editableAreaWithoutEnabled(element,role:role,bundle:running.bundleIdentifier)) && ControlPolicy.canReplace(role: role, current: rawValue as? String) && writable(element)
            let scroll = role == kAXScrollBarRole && enabled && Double(value) != nil && writable(element)
                    && string(element,kAXOrientationAttribute) != kAXHorizontalOrientationValue
            let focused = attribute(element,kAXFocusedAttribute) as? Bool == true
            if role != kAXWindowRole && (!label.isEmpty || !value.isEmpty || press || replace || scroll) {
                let id = controls.count + 1
                let canFocus = replace && !focused && writable(element,kAXFocusedAttribute)
                var identity: UUID?
                if replace || checked != nil || limits != nil || scroll {
                    if let previous = prior?.elements[id], CFEqual(previous,element) {
                        identity = prior?.scene.controls.first(where: { $0.id == id })?.identity
                    }
                    if identity == nil { identity = UUID() }
                }
                if label.count > 120 || value.count > 400 { truncated = true }
                controls.append(Control(id: id, role: role, label: String(label.prefix(120)),
                                        value: String(value.prefix(400)), press: press, replace: replace,
                                        path: parent, frame:frame, focused:focused ? true : nil, scroll:scroll ? true : nil,
                                        canFocus:canFocus ? true : nil,checked:checked,limits:limits,identity:identity))
                elements[id] = element
            }
            var children: CFArray?
            var count: CFIndex = 0
            if role == kAXScrollBarRole { continue }
            if AXUIElementGetAttributeValueCount(element, kAXChildrenAttribute as CFString, &count) == .success, count > 0 {
                if count > 100 { truncated = true; incompleteTree = true }
                if AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0, min(count, 100), &children) == .success,
                   let nodes = children as? [AXUIElement] {
                    let context = String((parent + "/" + role + (label.isEmpty ? "" : " " + String(label.prefix(32)))).suffix(120))
                    for (index,node) in nodes.enumerated().reversed() {
                        stack.append((node, context + "[\(index+1)]"))
                    }
                } else { incompleteTree = true; truncated = true }
            }
        }
        if windows, let others = attribute(app,kAXWindowsAttribute) as? [AXUIElement] {
            for (index,other) in others.prefix(24).enumerated() where !CFEqual(window,other) {
                let name = string(other,kAXTitleAttribute)
                var owner: pid_t = 0
                guard AXUIElementGetPid(other,&owner) == .success, owner == target.id,
                      !name.isEmpty, name.count <= 160, !Policy.sensitive(name),
                      attribute(other,kAXMinimizedAttribute) as? Bool == false else { continue }
                let id = 200 + index
                controls.append(Control(id:id,role:"Other window",label:name,value:"",press:false,replace:false,
                                        frame:bounds(other),switchWindow:true))
                elements[id] = other
            }
        }
        // An app with an AX window but no readable children can still be interpreted visually.
        controls.append(Control(id:0,role:"Application",label:target.name,value:"Bring to front",press:false,replace:false,navigation:true))
        elements[0] = window
        return Capture(window: window, scene: SceneState(app: target.name, window: title, controls: controls,
                                                        truncated: truncated, incompleteTree: incompleteTree ? true : nil), elements: elements)
    }
}

extension Desktop {
    private func bringForward(_ app: AXUIElement) throws {
        try Task.checkCancellation()
        AXUIElementSetMessagingTimeout(app,0.3)
        if attribute(app,kAXFrontmostAttribute) as? Bool != true {
            guard AXUIElementSetAttributeValue(app,kAXFrontmostAttribute as CFString,kCFBooleanTrue) == .success else {
                throw Problem("Cannot bring the selected app forward.")
            }
        }
    }

    func gesture(_ review: Review, frame: VisualFrame, target: Target, run: UUID) async throws {
        let action = review.proposal
        let expected = review.scene.withoutApps
        guard action.operation.pointer, review.risk == .consequential,
              try action.validate(in:expected,image:frame) == review.item,
              let before = snapshots[run]?[target], before.scene == expected,
              let rect = bounds(before.window), rect.equalTo(frame.bounds.integral),
              !Policy.sensitive(expected.window) else { throw Problem("Expired or inconsistent window picture.") }
        let path = try PointerPath(action,frame:frame)
        let app = AXUIElementCreateApplication(target.id)
        let initial = try read(target,matching:before,windows:navigating.contains(run))
        guard CFEqual(initial.window,before.window), initial.scene == expected else {
            throw Problem("The window changed during review.")
        }
        // A frontmost application may still have a normal window behind our approval UI.
        // Raise the exact reviewed window, never click through the covering surface.
        try await MainActor.run {
            try Task.checkCancellation()
            guard let destination = NSRunningApplication(processIdentifier:target.id),
                  destination.launchDate == target.launched else { throw Problem("The target restarted.") }
            if Bundle.main.bundleIdentifier == "local.tandem.mac" {
                NSApp.yieldActivation(to:destination)
                for window in NSApp.windows where window.isVisible && window.level == .normal && !(window is NSPanel) {
                    window.orderBack(nil)
                }
            }
        }
        try bringForward(app)
        try Task.checkCancellation()
        _ = AXUIElementPerformAction(before.window,kAXRaiseAction as CFString)
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system,0.25)
        func hitTarget(_ point: CGPoint) -> AXUIElement? {
            guard attribute(app,kAXFrontmostAttribute) as? Bool == true,
                  let focused = attribute(app,kAXFocusedWindowAttribute), CFEqual(focused,before.window),
                  bounds(before.window) == rect else { return nil }
            var hit: AXUIElement?
            var pid: pid_t = 0
            guard AXUIElementCopyElementAtPosition(system,Float(point.x),Float(point.y),&hit) == .success,
                  let hit, AXUIElementGetPid(hit,&pid) == .success, pid == target.id,
                  CFEqual(hit,before.window) || attribute(hit,kAXWindowAttribute).map({ CFEqual($0,before.window) }) == true
            else { return nil }
            return hit
        }
        // App activation and WindowServer hit testing settle independently.
        // Only wait on reads before capture. Never retry a mouse action.
        var consecutive = 0
        for _ in 0..<12 {
            try await Task.sleep(for:.milliseconds(80))
            consecutive = path.points.allSatisfy({ hitTarget($0) != nil }) ? consecutive + 1 : 0
            if consecutive == 2 { break }
        }
        guard consecutive == 2 else { throw Problem("Cannot confirm an unobstructed target in the foreground.") }
        func check(_ point: CGPoint) throws {
            guard let hit = hitTarget(point) else { throw Problem("Pointer target changed or was covered.") }
            let role = string(hit,kAXRoleAttribute)
            let label = string(hit,kAXTitleAttribute) + " " + string(hit,kAXDescriptionAttribute)
            guard !role.isEmpty, !ControlPolicy.protected(role:role,subrole:""), safeToRead(hit,role:role),
                  !Policy.sensitive(label), !Policy.sensitive(string(hit,kAXValueAttribute)),
                  ![kAXSheetRole,kAXMenuRole,kAXMenuItemRole,kAXMenuBarRole].contains(role),
                  !Policy.sensitive(string(before.window,kAXTitleAttribute)) else {
                throw Problem("Protected pointer target.")
            }
            let item = Control(id:-3,role:role,label:label,value:"",press:false,replace:false)
            _ = try Policy.check(action,item,in:expected)
        }
        try path.points.forEach(check)
        try await path.position()
        let current = try await WindowVision.capture(target:target,scene:expected,scope:.window)
        try path.recheck(frame,current)
        try path.points.forEach(check)
        try await path.send(action.operation,check:check)
    }
}

extension Desktop {
    func drop(_ approval:Review, pair:DropPair, from target:Target, run:UUID) async throws {
        guard approval.risk == .consequential, try pair.item(approval.proposal) == approval.item,
              let before = snapshots[run]?[target], before.scene == approval.scene.withoutApps else {
            throw Problem("Expired window pair.")
        }
        let fresh = try read(target,matching:before,windows:navigating.contains(run))
        guard fresh.scene == before.scene, CFEqual(fresh.window,before.window),
              bounds(before.window) == pair.source.bounds.integral else { throw Problem("Source changed.") }
        let receiver = pair.window.target
        let app = AXUIElementCreateApplication(target.id)
        let second = AXUIElementCreateApplication(receiver.id)
        AXUIElementSetMessagingTimeout(second,0.3)
        let candidates = (attribute(second,kAXWindowsAttribute) as? [AXUIElement] ?? []).filter {
            string($0,kAXTitleAttribute) == pair.window.title && bounds($0) == pair.destination.bounds.integral
        }
        guard candidates.count == 1, let other = candidates.first else { throw Problem("Cannot identify the receiving window.") }
        let (a,b) = try pair.endpoints(approval.proposal)
        let start = a.points[0], end = b.points[0]
        try await MainActor.run {
            try Task.checkCancellation()
            guard let active = NSRunningApplication(processIdentifier:target.id), active.launchDate == target.launched,
                  NSRunningApplication(processIdentifier:receiver.id)?.launchDate == receiver.launched else {
                throw Problem("One application restarted.")
            }
            if Bundle.main.bundleIdentifier == "local.tandem.mac" {
                NSApp.yieldActivation(to:active)
                for w in NSApp.windows where w.isVisible && w.level == .normal && !(w is NSPanel) { w.orderBack(nil) }
            }
        }
        try Task.checkCancellation()
        _ = AXUIElementPerformAction(other,kAXRaiseAction as CFString)
        try bringForward(app)
        _ = AXUIElementPerformAction(before.window,kAXRaiseAction as CFString)
        try await Task.sleep(for:.milliseconds(350))
        func endpoint(_ point:CGPoint,_ window:AXUIElement,_ owner:pid_t) throws {
            var hit:AXUIElement?
            var pid:pid_t = 0
            let system = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(system,0.3)
            guard AXUIElementCopyElementAtPosition(system,Float(point.x),Float(point.y),&hit) == .success,
                  let hit, AXUIElementGetPid(hit,&pid) == .success, pid == owner,
                  CFEqual(hit,window) || attribute(hit,kAXWindowAttribute).map({ CFEqual($0,window) }) == true else {
                throw Problem("Expose both window contents before dragging.")
            }
            let role = string(hit,kAXRoleAttribute)
            let label = string(hit,kAXTitleAttribute) + " " + string(hit,kAXDescriptionAttribute)
            guard !role.isEmpty, safeToRead(hit,role:role), !ControlPolicy.protected(role:role,subrole:""),
                  !Policy.sensitive(string(hit,kAXValueAttribute)),
                  ![kAXSheetRole,kAXMenuRole,kAXMenuItemRole,kAXMenuBarRole].contains(role)
            else { throw Problem("Protected drag endpoint.") }
            _ = try Policy.check(approval.proposal,Control(id:-5,role:role,label:label,value:"",press:false,replace:false),in:approval.scene)
        }
        func checkRoute(_ point:CGPoint) throws {
            guard let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]]
            else { throw Problem("Cannot inspect window order.") }
            guard NSRunningApplication(processIdentifier:target.id)?.launchDate == target.launched,
                  NSRunningApplication(processIdentifier:receiver.id)?.launchDate == receiver.launched else {
                throw Problem("The application changed during drag.")
            }
            var visible = Set<CGWindowID>()
            var top:CGWindowID?
            for row in all {
                guard let layer = row[kCGWindowLayer as String] as? Int, layer >= 0,
                      let id = row[kCGWindowNumber as String] as? CGWindowID,
                      let info = row[kCGWindowBounds as String] as? NSDictionary,
                      let rect = CGRect(dictionaryRepresentation:info) else { continue }
                if id == a.windowID || id == b.windowID {
                    let first = id == a.windowID
                    guard rect.integral == (first ? pair.source : pair.destination).bounds.integral,
                          row[kCGWindowOwnerPID as String] as? pid_t == (first ? target.id : receiver.id) else { throw Problem("Window moved.") }
                    visible.insert(id)
                }
                if top == nil && layer == 0 && rect.contains(point) { top = id }
            }
            guard visible.count == 2, top == a.windowID || top == b.windowID ||
                (top == nil && !pair.source.bounds.contains(point) && !pair.destination.bounds.contains(point))
            else { throw Problem("A third window intersects the drag. Place the windows next to one another.") }
        }
        guard attribute(app,kAXFrontmostAttribute) as? Bool == true,
              attribute(app,kAXFocusedWindowAttribute).map({ CFEqual($0,before.window) }) == true else {
            throw Problem("Source is not in front.")
        }
        try endpoint(start,before.window,target.id)
        try endpoint(end,other,receiver.id)
        try checkRoute(start)
        try checkRoute(end)
        try await a.position()
        let now = try await DropPair.capture(target,scene:before.scene,to:pair.window)
        try a.recheck(pair.source,now.source)
        try b.recheck(pair.destination,now.destination)
        try endpoint(start,before.window,target.id)
        try endpoint(end,other,receiver.id)
        try await a.send(.drag,to:end,check:checkRoute)
    }
}
