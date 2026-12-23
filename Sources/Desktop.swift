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
    private var snapshots: [UUID: [Target: Capture]] = [:]

    func observe(_ target: Target, run: UUID) throws -> SceneState {
        let capture = try read(target,matching:snapshots[run]?[target])
        if let old = snapshots[run]?[target], !CFEqual(old.window, capture.window) {
            throw Problem("The selected window changed. Start a new request to use it.")
        }
        try Task.checkCancellation()
        snapshots[run,default:[:]][target] = capture
        return capture.scene
    }

    func forget(_ run: UUID) { snapshots.removeValue(forKey: run) }

    func apply(_ proposal: Proposal, target: Target, run: UUID, expected: SceneState) async throws {
        guard let item = try proposal.validate(in: expected),
              let before = snapshots[run]?[target], before.scene == expected,
              let original = before.elements[item.id] else { throw Problem("This review expired.") }
        _ = try Policy.check(proposal, item, in: expected)
        let fresh: Capture
        do { fresh = try read(target,matching:before) }
        catch is TemporaryRead { throw Problem("Cannot verify the target. Nothing dispatched.") }
        guard fresh.scene == expected, CFEqual(before.window, fresh.window),
              let element = fresh.elements[item.id], CFEqual(original, element) else {
            throw Problem("The window or control changed during review. No action taken. Start again.")
        }
        try Task.checkCancellation()
        let result: AXError
        switch proposal.operation {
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

    private func read(_ target: Target, matching prior: Capture?) throws -> Capture {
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
        var truncated = false
        let start = ProcessInfo.processInfo.systemUptime
        while let (element,parent) = stack.popLast() {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime - start < 5 else { throw Problem("The app is responding slowly. Try a simpler window.") }
            if controls.count >= 80 || visited >= 240 { truncated = true; break }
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
                if count > 100 { truncated = true }
                if AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0, min(count, 100), &children) == .success,
                   let nodes = children as? [AXUIElement] {
                    let context = String((parent + "/" + role + (label.isEmpty ? "" : " " + String(label.prefix(32)))).suffix(120))
                    for (index,node) in nodes.enumerated().reversed() {
                        stack.append((node, context + "[\(index+1)]"))
                    }
                }
            }
        }
        // An app with an AX window but no readable children can still be interpreted visually.
        controls.append(Control(id:0,role:"Application",label:target.name,value:"Bring to front",press:false,replace:false,navigation:true))
        elements[0] = window
        return Capture(window: window, scene: SceneState(app: target.name, window: title, controls: controls,
                                                        truncated: truncated), elements: elements)
    }
}
