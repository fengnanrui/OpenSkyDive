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

    static let browsers = ["com.microsoft.edgemac","com.apple.Safari","com.google.Chrome","org.mozilla.firefox"]

    static func suggested() -> [AppChoice] {
        (browsers + ["com.apple.TextEdit","com.apple.Preview","com.apple.calculator",
         "com.apple.Notes","com.apple.iCal","com.apple.Maps","com.apple.Dictionary"]).compactMap {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier:$0),
                  url.path.hasPrefix("/System/Applications/") || url.path.hasPrefix("/Applications/") ||
                    ($0 == "com.apple.Safari" && url.path == "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"),
                  let choice = AppChoice(url), choice.id == $0 else { return nil }
            return choice
        }
    }

    var running: [NSRunningApplication] { NSRunningApplication.runningApplications(withBundleIdentifier:id) }

    func control(index: Int) -> Control {
        Control(id:1000+index,role:"Approved app",label:name,value:id,press:false,replace:false,openApp:true)
    }

    @MainActor func open(page: URL? = nil, search: SiteSearch? = nil) async throws -> Target {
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
        do {
            if let page {
                guard Self.browsers.contains(id),
                      search.map({ $0.url == page }) ?? (DirectOpen.pageURL(page.absoluteString) == page) else {
                    throw Problem("Check the requested browser and HTTPS address.")
                }
                app = try await NSWorkspace.shared.open([page], withApplicationAt:url, configuration:config)
            } else {
                app = try await NSWorkspace.shared.openApplication(at:url, configuration:config)
            }
        }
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

/// Search URLs can only be constructed from a known destination and a literal
/// user query. A supplied URL containing a query is still rejected by pageURL.
struct SiteSearch {
    enum Site: String, CaseIterable {
        case youtube = "www.youtube.com", baidu = "www.baidu.com"
        case google = "www.google.com", bing = "www.bing.com", bilibili = "www.bilibili.com"

        var aliases: String {
            switch self {
            case .youtube: return #"you\s*tube|油管"#
            case .baidu: return "baidu|百度"
            case .google: return "google|谷歌"
            case .bing: return "bing|必应"
            case .bilibili: return #"bilibili|哔哩哔哩|b\s*站"#
            }
        }
        var home: URL { URL(string:"https://" + rawValue + "/")! }
        var endpoint: (host:String,path:String,key:String) {
            switch self {
            case .youtube: return (rawValue,"/results","search_query")
            case .baidu: return (rawValue,"/s","wd")
            case .google, .bing: return (rawValue,"/search","q")
            case .bilibili: return ("search.bilibili.com","/all","keyword")
            }
        }
    }

    let site: Site
    let term: String
    let fillOnly: Bool

    var url: URL {
        guard !fillOnly else { return site.home }
        let route = site.endpoint
        var components = URLComponents()
        components.scheme = "https"
        components.host = route.host
        components.path = route.path
        let unreserved = CharacterSet(charactersIn:"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        components.percentEncodedQuery = route.key + "=" + term.addingPercentEncoding(withAllowedCharacters:unreserved)!
        return components.url!
    }

    func matches(_ address: URL) -> Bool {
        guard address.scheme == "https", address.user == nil, address.password == nil,
              address.port == nil, address.host == url.host, address.fragment == nil else { return false }
        if fillOnly { return (address.path == "/" || address.path.isEmpty) && address.query == nil }
        guard address.path == site.endpoint.path,
              let parts = URLComponents(string:address.absoluteString.replacingOccurrences(of:"+",with:"%20")) else { return false }
        return parts.queryItems?.filter { $0.name == site.endpoint.key }.map(\.value) == [term]
    }
}

/// A single, user-authored launch. No model response, page content or AX
/// observation is ever interpreted as a URL or command here.
struct DirectOpen {
    let app: AppChoice
    let page: URL?
    let inferredHandle: Bool
    private(set) var search: SiteSearch? = nil

    /// Only the local single-command parser can supply this destination.
    /// Unknown paths may perform an action in a signed-in browser.
    var handsFree: Bool {
        guard let page else { return true }
        if let search { return search.url == page }
        if page.path.isEmpty || page.path == "/" { return true }
        return page.host == "www.youtube.com" &&
            page.path.range(of:#"^/@[a-zA-Z0-9_.-]{3,30}$"#,options:.regularExpression) != nil
    }

    static func pageURL(_ text: String) -> URL? {
        // Keep the exact address visible. Reject credentials, escapes, ports,
        // queries, fragments and ambiguous hosts instead of stripping them.
        guard text.utf8.count <= 180, text.utf8.allSatisfy({ $0 < 128 }),
              text.range(of: #"^https://(?:[a-zA-Z0-9][a-zA-Z0-9-]*\.)+[a-zA-Z]{2,63}(?:/[a-zA-Z0-9._~@/-]*)?\z"#,
                         options: .regularExpression) != nil,
              let url = URL(string:text), let host = url.host, !Policy.sensitive(text),
              host.split(separator:".").allSatisfy({ !$0.hasSuffix("-") && !$0.lowercased().hasPrefix("xn--") && $0.count <= 63 }),
              !url.pathComponents.contains(".."), !url.pathComponents.contains(".") else { return nil }
        return url
    }

    private static func capture(_ pattern:String, in text:String) -> String? {
        guard let expression = try? NSRegularExpression(pattern:"(?i)^" + pattern + #"\z"#),
              let match = expression.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)),
              let range = Range(match.range(at:1),in:text) else { return nil }
        return String(text[range])
    }

    private static func siteTask(_ task:String, app:AppChoice) -> DirectOpen? {
        let verb = #"(?:打开|进入|访问|前往|去|上|到|在|open |visit |go to )"#
        let join = #"(?:\.(?=\s|搜索|然后|在搜索))?[\s，,。；;]*(?:(?:然后|接着|并且|并|再|and then |then |and )\s*)?(?:帮我\s*)?"#
        for site in SiteSearch.Site.allCases {
            let domain = NSRegularExpression.escapedPattern(for:String(site.rawValue.dropFirst(4)))
            let name = #"(?:(?:https://)?(?:www\.)?"# + domain + #"/?|"# + site.aliases + ")"
            if capture(verb + #"?\s*("# + name + #")(?:网站|首页|主页)?[.!]?"#,in:task) != nil {
                return DirectOpen(app:app,page:site.home,inferredHandle:false)
            }
            let prefix = verb + #"?\s*"# + name + #"\s*(?:的?(?:网站|首页|主页|网页))?(?:上|里|中)?"# + join
            let fill = #"(?:在\s*)?搜索(?:框|栏)(?:中|里|内)?\s*(?:输入|填入|填写|键入)"#
            let submit = #"(?:搜索一下|搜索(?!\s*[框栏])|搜一下|搜一搜|搜(?!索)|查找|search (?:for )?)"#
            let tail = #"\s*[:：]?\s*(.+)"#
            let input = capture(prefix + fill + tail,in:task)
            guard var term = input ?? capture(prefix + submit + tail,in:task) else { continue }
            let submitSuffix = #"(?:[，,。]\s*(?:然后|再)?|(?:并|然后|再))\s*(?:按下?|点击)?(?:回车(?:搜索)?|提交搜索|百度一下|搜索)$"#
            let submitAfterFill = input != nil && term.range(of:submitSuffix,options:.regularExpression) != nil
            if submitAfterFill { term = term.replacingOccurrences(of:submitSuffix,with:"",options:.regularExpression) }
            else if input != nil {
                term = term.replacingOccurrences(of:#"[，,。]\s*(?:不要|别|不用|不)(?:按)?(?:提交|回车|搜索)$"#,with:"",options:.regularExpression)
            }
            term = term.trimmingCharacters(in:.whitespaces)
            if let first = term.first, let last = term.last, term.count >= 2,
               ["「":"」","“":"”","\"":"\"","‘":"’"][String(first)] == String(last) {
                term = String(term.dropFirst().dropLast())
            }
            // Do not turn a second instruction, a private value or a request
            // to type without submitting into an outbound search.
            guard !term.isEmpty, term.utf8.count <= 240, !Policy.sensitive(term),
                  term.range(of:#"(?i)(^[框栏]|[。；;，,！？\n]|然后|接着|并且|再帮我|并(?:打|点|发|提|搜)|不(?:要|用|提交)|别提交|勿提交|https?://|\b(?:and then|then|without|don't|do not)\b)"#,options:.regularExpression) == nil else { return nil }
            let search = SiteSearch(site:site,term:term,fillOnly:input != nil && !submitAfterFill)
            return DirectOpen(app:app,page:search.url,inferredHandle:false,search:search)
        }
        return nil
    }

    static func frontBrowser(_ foreground:Target?, apps:[AppChoice]) -> AppChoice? {
        guard let foreground else { return nil }
        return apps.first { app in
            AppChoice.browsers.contains(app.id) && app.running.contains {
                $0.processIdentifier == foreground.id && $0.launchDate == foreground.launched
            }
        }
    }

    static func followUp(_ command:String) -> Bool {
        command.range(of:#"(?i)^(?:请(?:帮我)?|帮我|please )?\s*(?:搜索(?!\s*[框栏])|搜(?!索)|search )\s*\S"#,options:.regularExpression) != nil
    }

    static func mentionsWebTask(_ command:String) -> Bool {
        let site = #"(?i)(?:浏览器|edge\b|edge(?=\p{Han})|chrome|safari|firefox|you\s*tube|油管|百度|谷歌|必应|哔哩哔哩|https?://|\.[a-z]{2,10}(?![a-z]))"#
        return command.range(of:site,options:.regularExpression) != nil &&
            command.range(of:#"(?i)(?:打开|进入|访问|搜索|搜一下|搜一搜|search|open |visit )"#,options:.regularExpression) != nil
    }

    static func match(_ command:String, apps:[AppChoice], browser:AppChoice? = nil, currentSite:SiteSearch.Site? = nil) -> DirectOpen? {
        guard command.utf8.count <= 512, !Policy.sensitive(command),
              !command.unicodeScalars.contains(where:{ $0.properties.isBidiControl || $0.value < 32 }) else { return nil }
        let request = command.replacingOccurrences(of:#"(?i)^(?:请(?:帮我)?|帮我|please )\s*"#,with:"",options:.regularExpression)
            .replacingOccurrences(of:#"[。！]$"#,with:"",options:.regularExpression)
        if let currentSite, let browser, apps.contains(browser), followUp(command) {
            return siteTask(currentSite.rawValue + " " + request,app:browser)
        }
        let defaultBrowser = browser?.url ?? NSWorkspace.shared.urlForApplication(toOpen:URL(string:"https://example.org/")!)?.resolvingSymlinksInPath()
        // A trailing browser name is part of the instruction, never part of a
        // search term for another browser, even if that app is unavailable.
        let explicitSuffix = request.range(of:#"(?i)(?:用|使用|通过| in | with | using )\s*(?:(?:Microsoft )?Edge|Safari|(?:Google )?Chrome|Firefox)\s*(?:浏览器)?[。.!！]?$"#,options:.regularExpression) != nil
        let aliases = ["com.microsoft.edgemac":"edge", "com.google.Chrome":"chrome",
                       "com.apple.TextEdit":"文本编辑", "com.apple.Preview":"预览", "com.apple.calculator":"计算器",
                       "com.apple.Notes":"备忘录", "com.apple.iCal":"日历", "com.apple.Maps":"地图"]
        let matches = apps.compactMap { app -> DirectOpen? in
            let names = ([app.name] + [aliases[app.id]].compactMap { $0 }).map(NSRegularExpression.escapedPattern)
            let name = "(?:" + names.joined(separator:"|") + ")"
            if capture(#"(?:打开|启动|进入|切换到|open |launch |switch to )\s*("# + name + #")\s*(?:浏览器)?[。.!！]?"#,in:request) != nil {
                return DirectOpen(app:app,page:nil,inferredHandle:false)
            }
            guard AppChoice.browsers.contains(app.id) else { return nil }
            let prefix = #"(?:用|使用|通过|在|打开|启动|进入|切换到|using |use |open |launch )?\s*"# + name +
                #"\s*(?:浏览器|browser)?\s*(?:中|里)?[\s,，。;；]*(?:(?:然后|接着|并|再|and then |then |and )\s*)?(?:帮我\s*)?(.+)"#
            let suffix = #"(.+?)[\s,，]*(?:用|使用|通过| in | with | using )\s*"# + name + #"\s*(?:浏览器)?[。.!！]?"#
            guard let task = capture(prefix,in:request) ?? capture(suffix,in:request) ??
                    (!explicitSuffix && app.url == defaultBrowser ? request : nil) else { return nil }
            if let launch = siteTask(task,app:app) { return launch }
            // Infer only the scheme on an explicit request for a bare host.
            // Paths still require a complete, validated HTTPS URL.
            if let address = capture(#"(?:打开|进入|访问|前往|去|open |visit |go to )\s*(https://\S+|[a-z0-9.-]+\.[a-z]{2,63}/?)"#,in:task) {
                let full = address.hasPrefix("https://") ? address : "https://" + address
                guard let url = pageURL(full) else { return nil }
                return DirectOpen(app:app,page:url,inferredHandle:false)
            }
            let handle = #"(@?[a-z0-9_][a-z0-9_. -]{1,28}[a-z0-9_])"#
            let zh = #"(?:去|在|到|打开)?\s*You\s*Tube\s*(?:上)?\s*(?:打开|访问|进入|查看)?\s*"# + handle + #"\s*(?:的)?(?:频道主页|主页|频道|首页)[。！]?"#
            let en = #"(?:open|visit|go to) (?:the )?You\s*Tube channel (?:for )?(@?[a-z0-9_][a-z0-9_.-]{1,28}[a-z0-9_])[.!]?"#
            guard let channel = capture(zh,in:task) ?? capture(en,in:task),
                  let url = pageURL("https://www.youtube.com/@" + channel.trimmingCharacters(in:CharacterSet(charactersIn:"@")).replacingOccurrences(of:" ",with:"")) else { return nil }
            return DirectOpen(app:app,page:url,inferredHandle:!channel.hasPrefix("@") || channel.contains(" "))
        }
        return matches.count == 1 ? matches[0] : nil
    }
}

/// No keyboard content, event tap or synthetic key injection. Foreground
/// work yields if the person has taken the desktop back during planning.
struct DesktopActivity {
    private static func sample() -> [UInt32] {
        [CGEventType.keyDown,.leftMouseDown,.rightMouseDown,.otherMouseDown,.scrollWheel,.leftMouseDragged].map {
            CGEventSource.counterForEventType(.hidSystemState,eventType:$0)
        }
    }
    private let counts = sample()
    private let start = NSEvent.mouseLocation
    var receivedInput: Bool { Self.sample() != counts }
    var changed: Bool {
        let now = NSEvent.mouseLocation
        return receivedInput || hypot(now.x-start.x,now.y-start.y) > 16
    }
}

extension SceneState {
    var withoutApps: SceneState {
        SceneState(app:app,window:window,controls:controls.filter { $0.openApp != true },truncated:truncated,incompleteTree:incompleteTree)
    }
}

/// Only explicit, single-purpose instructions qualify for these local routes.
enum ScreenCommand: Equatable {
    case note(String), clear, mark(String), scroll(Operation)
    case pen, undoInk, finishInk

    static func read(_ request:String) -> Self? {
        let text = request.trimmingCharacters(in:.whitespacesAndNewlines)
            .replacingOccurrences(of:#"(?i)^(?:请(?:帮我)?|帮我|please )\s*"#,with:"",options:.regularExpression)
        let normalized = text.lowercased().trimmingCharacters(in:.punctuationCharacters)
        if ["画笔","打开画笔","自由绘图","屏幕画笔","开始画画","屏幕绘图","draw on screen","open pen","free draw"].contains(normalized) {return .pen}
        if ["撤销一笔","撤销上一步绘图","undo stroke"].contains(normalized) {return .undoInk}
        if ["收起画笔","完成绘图","结束绘图","finish drawing"].contains(normalized) {return .finishInk}
        if ["清除标注","清除标记","清除便签","clear annotations","clear markings","clear note"].contains(normalized) {
            return .clear
        }
        let scroll = normalized.replacingOccurrences(of:#"^在?(?:这个|当前)(?:窗口|网页|页面)(?:里|中)?\s*"#,with:"",options:.regularExpression)
        if ["往下滚动","向下滚动","往下滑","往下滑动","向下滑动","往下翻一页","向下翻一页","下翻一页","scroll down","scroll this window down"].contains(scroll) { return .scroll(.scrollDown) }
        if ["往上滚动","向上滚动","往上滑","往上滑动","向上滑动","往上翻一页","向上翻一页","上翻一页","scroll up","scroll this window up"].contains(scroll) { return .scroll(.scrollUp) }
        let forms = [
            #"(?i)^(?:屏幕便签|留个便签|在屏幕上写下|leave a note|screen note)[ ，,:：]*"#,
            #"(?i)^(?:(?:在)?(?:这个窗口|当前窗口)?(?:指给我看|指出|圈出|标出)|show me (?:where to find )?|highlight |point to )\s*"#
        ]
        for (index,pattern) in forms.enumerated() {
            guard let prefix = text.range(of:pattern,options:.regularExpression) else { continue }
            let value = String(text[prefix.upperBound...]).trimmingCharacters(in:.whitespacesAndNewlines)
            guard !value.isEmpty, value.count <= 140, !Policy.sensitive(value),
                  !value.unicodeScalars.contains(where:{ $0.properties.isBidiControl || $0.value < 32 }) else { return nil }
            if index == 0 { return .note(value) }
            let label = value.trimmingCharacters(in:CharacterSet(charactersIn:"“”\"。!?！？"))
            return label.isEmpty ? nil : .mark(label)
        }
        return nil
    }

    var usesWindow: Bool {
        switch self {
        case .mark, .scroll: return true
        default: return false
        }
    }
}
