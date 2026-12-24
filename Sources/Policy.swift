import Foundation

enum Risk: String { case regular, consequential }

enum Policy {
    // Deliberately conservative. Never rely on the model to identify secrets or forbidden targets.
    static func sensitive(_ string: String) -> Bool {
        string.range(of: #"(?i)(pass(word|code)|secret|one.time.code|api[ _-]?key|private.key|credential|银行卡|验证码|密码|密钥|token\b|\bBearer\s+|sk-[a-z0-9_-]{10,}|gh[pousr]_[a-z0-9_]{12,}|\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}|(?:\d[ -]?){9,})"#, options: .regularExpression) != nil
    }

    static func allowedApp(_ app: String, bundle: String? = nil) -> Bool {
        let unsafe = ["com.apple.terminal", "com.apple.systempreferences", "com.apple.scripteditor2",
                      "com.apple.keychainaccess", "com.apple.passwords", "com.googlecode.iterm2"]
        return !unsafe.contains(bundle?.lowercased() ?? "") &&
            app.range(of: "(?i)(terminal|iterm|keychain|system settings|passwords|script editor|系统设置|终端|钥匙串)", options: .regularExpression) == nil
    }

    // A model cannot declare a step safe. Only named, readback-capable
    // navigation primitives on the current, explicitly authorized surface qualify.
    static func automatic(_ review: Review, web: Bool) -> Bool {
        guard review.risk == .regular else { return false }
        let op = review.proposal.operation, item = review.item
        if web { return op == .reveal || op == .expand || (op == .press && item.browsing && item.role == "Web link") }
        return (op == .focus && item.canFocus == true) ||
               ([.scrollDown,.scrollUp].contains(op) && item.scroll == true)
    }

    static func check(_ p: Proposal, _ c: Control, in scene: SceneState) throws -> Risk {
        let label = c.label + " " + c.value
        if !c.browsing && scene.controls.contains(where: { $0.id != c.id && $0.label == c.label && $0.role == c.role &&
                $0.value == c.value && ($0.frame == nil || c.frame == nil || $0.frame == c.frame) }) {
            throw Problem("Cannot distinguish multiple matching targets.")
        }
        guard allowedApp(scene.app), !sensitive(label), !sensitive(p.text ?? ""), !sensitive(p.finalValue(for:c) ?? ""),
              label.range(of: "(?i)(grant access|allow access|run script|execute command|enable accessibility|允许访问|运行脚本|授予权限)", options: .regularExpression) == nil,
              !(p.finalValue(for:c) ?? "").unicodeScalars.contains(where: { $0.properties.isBidiControl || $0.value == 0x200B }) else {
            throw Problem("Local policy blocked a protected action or sensitive value.")
        }
        let serious = (p.operation == .expand ? c.label : label).range(of: "(?i)(send|post|publish|confirm|save|delete|erase|remove|pay|buy|purchase|transfer|submit|order|share|upload|checkout|install|close|quit|trash|accept|approve|continue|allow|发送|删除|保存|付款|支付|提交|发布|购买|转账|清空|同意|确认|允许)", options: .regularExpression) != nil
        let publicLink = c.browsing && c.role == "Web link" && p.operation == .press
        if c.edge != nil && (p.operation == .press || p.operation.writesText) {
            let restricted = #"\b(?:cart|logout|log out|sign out|sign in|download|subscribe|reset|authorize|add|cancel|disable|enable|change password|disconnect)\b|购物车|注销|登录|下载|订阅|授权|禁用"#
            if c.edge == .other || serious || label.lowercased().range(of:restricted,options:.regularExpression) != nil ||
                (p.operation.writesText && !c.value.isEmpty) {return .consequential}
        }
        if p.operation == .hover && scene.controls.contains(where:{$0.edge == .canvas}) {return .regular}
        let modifiesControl = [.choose, .dragAcross, .handoff, .check, .uncheck, .setSlider, .openApp, .switchWindow].contains(p.operation) || p.operation.pointer || (c.role.hasPrefix("Web ") && (p.operation.writesText || (p.operation == .press && !publicLink)))
        return modifiesControl || serious || (p.operation.writesText && !c.value.isEmpty) ? .consequential : .regular
    }
}

enum ResultCheck {
    static func verified(_ review: Review, after: SceneState) -> Bool {
        if review.proposal.operation == .switchWindow {
            return review.scene.app == after.app && review.item.label == after.window
        }
        guard review.scene.app == after.app,
              let field = after.controls.first(where: { $0.id == review.item.id }),
              field.identity == review.item.identity, field.path == review.item.path,
              field.label == review.item.label, field.role == review.item.role else { return false }
        let action = review.proposal
        switch action.operation {
        case .choose: return field.value == action.text
        case .expand: return field.expand == false
        case .reveal: return field.reveal == false
        case .replace, .append:
            // AX values with an unreadable or clipped suffix cannot prove a write.
            return field.replace && field.value == action.finalValue(for:review.item) && field.value != review.item.value
        case .check, .uncheck:
            return field.checked == (action.operation == .check) && field.checked != review.item.checked
        case .setSlider:
            guard let number = Double(action.text ?? ""), field.limits == review.item.limits else { return false }
            return Double(field.value) == number && Double(review.item.value) != number
        case .focus: return field.focused == true && review.item.focused != true
        case .scrollDown, .scrollUp:
            guard field.scroll == true, let a = Double(review.item.value), let b = Double(field.value) else { return false }
            return action.operation == .scrollDown ? b > a : b < a
        default: return false
        }
    }

    // A single explicit field/value goal can be proved locally. Never infer success for
    // a multi-step goal simply because its last write was accepted.
    static func matchesGoal(_ request: String, _ review: Review) -> Bool {
        let name = review.item.label
        guard !name.isEmpty, review.scene.controls.filter({ $0.label.caseInsensitiveCompare(name) == .orderedSame }).count == 1 else { return false }
        let label = NSRegularExpression.escapedPattern(for:name)
        let text = NSRegularExpression.escapedPattern(for:review.proposal.text ?? "")
        let start = #"^(?i:(?:please )?"#
        let end = #"[.!]?$"#
        let expression: String
        switch review.proposal.operation {
        case .replace where !text.isEmpty:
            expression = start + #"(?:set|replace|change) (?:the )?"# + label +
                #"(?:(?: field)? (?:to|with) (?:just the word )?))"# + text + end
        case .append where !text.isEmpty:
            expression = start + "append )" + text + "(?i: to (?:the )?" + label + "(?: field)?)" + end
        case .check, .uncheck:
            expression = start + review.proposal.operation.rawValue + " (?:the )?" + label + "(?: checkbox)?)" + end
        case .setSlider:
            expression = start + "set (?:the )?" + label + "(?: slider)? to )" + text + end
        case .focus:
            expression = start + "focus (?:the )?" + label + "(?: field)?)" + end
        default: return false
        }
        return request.range(of:expression,options:.regularExpression) != nil
    }

    static func end(_ p: Proposal, practice: Bool) -> Phase {
        if practice { return .finished }
        switch p.operation {
        case .blocked: return .blocked
        case .needsInput: return .needsInput
        case .failed: return .failed
        case .done where p.summary.lowercased().hasPrefix("blocked"): return .blocked
        default: return .unverified
        }
    }
}
