import SwiftUI

private final class CommandPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var escape: (() -> Void)?
    private var anchor: NSPoint?
    private var placed: NSRect?

    override func sendEvent(_ event:NSEvent) {
        if event.type == .keyDown, event.keyCode == 2, !event.isARepeat,
           event.modifierFlags.intersection([.command,.option,.control,.shift]) == .command {
            NotificationCenter.default.post(name:.commandVoice,object:nil)
            return
        }
        if event.type == .keyDown, event.keyCode == 53, !event.isARepeat,
           (firstResponder as? NSTextView)?.hasMarkedText() != true {
            escape?()
            return
        }
        super.sendEvent(event)
    }

    func fit(_ size:CGSize, on destination:NSScreen? = nil) {
        guard size.width > 1, size.height > 1 else { return }
        let size = CGSize(width:ceil(size.width),height:ceil(size.height))
        guard let area = (destination ?? screen ?? NSScreen.main)?.visibleFrame else { return }
        // A larger review may have to shift inward. Keep the user's original
        // position so the small command field returns to the same spot.
        if placed != nil && placed != frame {
            anchor = NSPoint(x:frame.midX,y:frame.maxY)
        }
        let top = anchor.flatMap { area.contains($0) ? $0 : nil }
            ?? NSPoint(x:area.midX,y:area.maxY-12)
        anchor = top
        let rect = NSRect(x:max(area.minX,min(round(top.x-size.width/2),area.maxX-size.width)),
                          y:max(area.minY,min(top.y-size.height,area.maxY-size.height)),
                          width:size.width,height:size.height)
        placed = rect
        guard frame != rect else { return }
        setFrame(rect,display:true)
        invalidateShadow()
    }
}

extension Notification.Name {
    static let focusCommand = Notification.Name("OpenSkyDiveFocusCommand")
    static let commandVoice = Notification.Name("OpenSkyDiveCommandVoice")
}

@MainActor
final class LauncherController: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let session = Session()
    let voice = Voice()
    lazy var reader=DocumentReader(session:session)
    private var panel: CommandPanel?
    private var advanced: NSWindow?
    private var preferences: NSWindow?
    private var quitting = false

    func applicationDidFinishLaunching(_ notification:Notification) {
        session.provider.local = LocalModel.available
        // Keychain can wait for user interaction. Never block the command
        // bar or replace a provider selected while the prompt was pending.
        if Bundle.main.bundleIdentifier=="local.tandem.mac" {
            let arguments=CommandLine.arguments
            if let index=arguments.firstIndex(of:"--openai-profile"){
                do {
                    guard index+1<arguments.count else {throw Problem("Missing configuration file.")}
                    session.provider=try Provider.openAIConfiguration(from:URL(fileURLWithPath:arguments[index+1]))
                } catch {session.keychainIssue="Could not read the selected OpenAI profile. Check Settings."}
            } else {
                let original=session.provider
                Task {
                    do {
                        let saved=try await Task.detached {try SavedAPI.standard.load()}.value
                        guard let saved,session.provider==original,!session.savedAPI else {return}
                        guard !session.phase.active,preferences==nil,advanced==nil else {
                            session.keychainIssue="A saved API became available while busy. Reopen the app to restore it."
                            return
                        }
                        session.provider=saved
                        session.savedAPI=true
                        reader.refreshProvider()
                    } catch {
                        if !session.savedAPI {session.keychainIssue="Could not restore the saved API. Check Keychain access or save it again."}
                    }
                }
            }
        }
        session.live = true
        session.presentCue = Highlight.shared.present
        session.presentStroke = { points,color in
            guard let primary=NSScreen.screens.first else {return false}
            return ScreenInk.shared.draw(points.map{ CGPoint(x:$0.x,y:primary.frame.maxY-$0.y) },color:color)
        }
        remember(NSWorkspace.shared.frontmostApplication)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(activated(_:)),
            name:NSWorkspace.didActivateApplicationNotification,object:nil)
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(suspendInput(_:)),
                name:name,object:nil)
        }
        Companion.shared.install(for:session) { [weak self] in
            guard let self else { return }
            if self.panel?.isKeyWindow == true && !self.session.phase.active {
                self.voice.stop()
                Companion.shared.conversation.close()
                self.panel?.orderOut(nil)
            } else { self.show() }
        }
        if CommandLine.arguments.contains("--reader") {reader.show()} else {show()}
    }

    @objc private func activated(_ notification:Notification) {
        remember(notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
    }

    private func remember(_ app:NSRunningApplication?) {
        guard let app, app.activationPolicy == .regular, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        session.foreground = app.localizedName.map { Target(id:app.processIdentifier,name:$0,launched:app.launchDate) }
    }

    func applicationShouldHandleReopen(_ sender:NSApplication, hasVisibleWindows flag:Bool) -> Bool {
        if let window = preferences ?? advanced { focus(window) } else { show() }
        return false
    }

    func applicationWillTerminate(_ notification:Notification) {
        quitting = true
        voice.stop()
        Companion.shared.invoke(2)
    }

    func applicationDidHide(_ notification:Notification) {
        suspendInput(notification)
    }

    @objc private func suspendInput(_ notification:Notification) {
        reader.suspend()
        ScreenInk.shared.clear()
        voice.stop()
        Companion.shared.conversation.close()
        NotificationCenter.default.post(name:.openskydiveStopVoice,object:nil)
        if session.phase.active { session.pause() }
    }

    func applicationDidChangeScreenParameters(_ notification:Notification) {
        if let panel { panel.fit(panel.frame.size) }
    }

    private func focus(_ window:NSWindow) {
        if NSApp.isHidden { NSApp.unhide(nil) }
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps:true)
        window.makeKeyAndOrderFront(nil)
        window.attachedSheet?.makeKeyAndOrderFront(nil)
    }

    func show() {
        if let preferences { focus(preferences); return }
        if let advanced {
            if session.phase.active || session.browser.manual || advanced.attachedSheet != nil {
                focus(advanced)
            } else { advanced.close() }
            return
        }
        if panel == nil {
            let bar = CommandPanel(contentRect:NSRect(x:0,y:0,width:CommandBar.width,height:CommandBar.height),
                                   styleMask:.borderless,backing:.buffered,defer:false)
            bar.title = "Control computer"
            bar.level = .floating
            bar.hidesOnDeactivate = false
            bar.isMovableByWindowBackground = true
            bar.isOpaque = false
            bar.backgroundColor = .clear
            bar.hasShadow = true
            bar.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
            bar.delegate = self
            bar.escape = { [weak self] in self?.escape() }
            let host = NSHostingView(rootView:CommandBar(session:session,voice:voice,
                chat:Companion.shared.conversation,
                settings:{ [weak self] in self?.settings() },
                resize:{ [weak bar] size in bar?.fit(size) }))
            host.sizingOptions = []
            host.frame = bar.contentView!.bounds
            host.autoresizingMask = [.width,.height]
            bar.contentView?.addSubview(host)
            panel = bar
            Companion.shared.conversation.composer = voice
            Companion.shared.quickEntry = { [weak self] in
                guard let self else { return }
                self.show()
                if self.session.phase.active { self.session.pause() }
            }
        }
        if let panel {
            let mouse = NSEvent.mouseLocation
            panel.fit(panel.frame.size, on:NSScreen.screens.first(where:{ $0.frame.contains(mouse) }) ?? NSScreen.main)
            focus(panel)
            DispatchQueue.main.async { [weak panel] in
                guard panel?.isKeyWindow == true else { return }
                NotificationCenter.default.post(name:.focusCommand,object:nil)
            }
        }
    }

    private func escape() {
        if voice.listening { voice.stop(); return }
        if session.phase.active { Companion.shared.invoke(2); return }
        if Companion.shared.conversation.audio != nil { Companion.shared.conversation.close(); return }
        if (!session.events.isEmpty && session.phase != .stopped) || !voice.issue.isEmpty || !Companion.shared.conversation.issue.isEmpty {
            voice.issue = ""
            Companion.shared.conversation.issue = ""
            session.clearLog()
            return
        }
        panel?.orderOut(nil)
    }

    func windowDidResignKey(_ notification:Notification) {
        if notification.object as? NSWindow === panel, voice.listening { voice.stop() }
    }

    func settings() {
        if let preferences { focus(preferences); return }
        guard !session.phase.active, advanced?.attachedSheet == nil else { return }
        voice.stop()
        Companion.shared.conversation.close()
        panel?.orderOut(nil)
        let window = NSWindow(contentRect:.zero,styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.title = "OpenSkyDive Settings"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView:Setup(session:session,voice:voice,closeWindow:{ [weak window] in window?.close() }))
        window.center()
        preferences = window
        focus(window)
    }

    func workspace(demo:Bool = false) {
        if let preferences { focus(preferences); return }
        if let advanced {
            if demo, session.live, !session.phase.active, !session.browser.manual, advanced.attachedSheet == nil {
                Companion.shared.conversation.composer?.stop()
                Companion.shared.dismissReply()
                session.switchWorkspace(live:false,web:false)
            }
            focus(advanced)
            return
        }
        guard !session.phase.active else { show(); return }
        voice.stop()
        Companion.shared.conversation.close()
        Companion.shared.quickEntry = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        session.clearLog()
        session.switchWorkspace(live:!demo,web:false)
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:1024,height:720),
                              styleMask:[.titled,.resizable,.closable,.miniaturizable],backing:.buffered,defer:false)
        window.title = "OpenSkyDive"
        window.isReleasedWhenClosed = false
        window.delegate = self
        let host = NSHostingView(rootView:Workspace(session:session,voice:voice))
        window.contentView = host
        window.setContentSize(NSSize(width:1024,height:720))
        window.center()
        advanced = window
        focus(window)
    }

    func windowWillClose(_ notification:Notification) {
        guard let window = notification.object as? NSWindow, !quitting else { return }
        if window === preferences {
            preferences = nil
            if let advanced { focus(advanced); return }
        } else if window === advanced {
            advanced = nil
            window.contentView = nil
            Companion.shared.invoke(2)
            session.clearLog()
            session.switchWorkspace(live:true,web:false)
            session.target = nil
            session.destinations = []
            session.navigate = false
            session.extended = false
        } else { return }
        show()
    }
}

private struct FrostedGlass: NSViewRepresentable {
    func makeNSView(context:Context) -> NSVisualEffectView {
        let glass = NSVisualEffectView()
        glass.blendingMode = .behindWindow
        glass.material = .hudWindow
        glass.state = .active
        return glass
    }
    func updateNSView(_ view:NSVisualEffectView,context:Context) {}
}

struct CommandBar: View {
    static let width:CGFloat = 302
    static let height:CGFloat = 48
    @ObservedObject var session: Session
    @ObservedObject var voice: Voice
    @ObservedObject var chat: Conversation
    let settings: () -> Void
    let resize: (CGSize) -> Void
    @FocusState private var focused: Bool
    @State private var prefix = ""
    @State private var omitted = Set<Int>()

    private var listening: Bool { voice.listening || chat.audio != nil }
    private var issue: String { !voice.issue.isEmpty ? voice.issue : chat.issue }

    var body: some View {
        VStack(spacing:8) {
            if session.phase.active {
                taskCard
            } else {
                field
                if !issue.isEmpty || !session.events.isEmpty && session.phase != .stopped {
                    result
                }
            }
        }
        .fixedSize()
        .background(GeometryReader { geo in
            Color.clear.onChange(of:geo.size,initial:true) { _,size in
                DispatchQueue.main.async { resize(size) }
            }
        })
        .onReceive(NotificationCenter.default.publisher(for:.focusCommand)) { _ in focus() }
        .onReceive(NotificationCenter.default.publisher(for:.commandVoice)) { _ in dictate() }
        .onReceive(NotificationCenter.default.publisher(for:.openskydiveStopVoice)) { _ in voice.stop(); chat.close() }
        .onChange(of:voice.transcript) { _,words in
            if !session.phase.active { session.draft = prefix + words }
        }
        .onChange(of:chat.audio != nil) { _,on in if !on { focus() } }
        .onChange(of:voice.listening) { _,listening in if !listening { focused = true } }
        .onChange(of:session.phase) { _,phase in
            if phase.active {
                chat.progress(session)
            } else {
                omitted.removeAll()
                if phase == .stopped || phase == .failed { chat.close() }
                else { chat.progress(session) }
            }
        }
        .onChange(of:session.activeTarget) { _,_ in omitted.removeAll() }
    }

    private func focus() {
        if session.phase == .paused {
            NotificationCenter.default.post(name:.openskydiveFocusReply,object:nil)
        } else if !session.phase.active { focused = true }
    }

    private func dictate() {
        if chat.audio != nil { chat.muteForTyping(session); focus(); return }
        if voice.listening { voice.end(); return }
        guard !session.browser.manual else { voice.issue = "Finish private sign-in first."; return }
        voice.refresh()
        guard voice.mic && voice.speech else {
            if session.phase.active { chat.issue = "Enable the microphone and speech in Settings first." }
            else { settings() }
            return
        }
        voice.issue = ""
        if #available(macOS 26,*), session.supportsLiveTalk {
            chat.begin(session,commands:true)
        } else if !session.phase.active {
            prefix = session.draft + (session.draft.isEmpty ? "" : " ")
            let empty = prefix.isEmpty
            voice.start { words in
                guard empty, !session.phase.active, !Conversation.isStop(words) else { return }
                session.draft = words
                session.start(entry:.spoken)
            }
        }
    }

    private var field: some View {
        let hint = chat.audio != nil && !chat.ready ? "Starting audio…" :
            voice.finishing ? "Transcribing…" : listening ? chat.listeningHint : "Control computer"
        return HStack(spacing:6) {
            TextField("Control computer",text:chat.audio == nil ? $session.draft : .constant(chat.reply),
                      prompt:Text(hint).foregroundColor(.white))
                .textFieldStyle(.plain).font(.system(size:16,weight:.semibold))
                .foregroundStyle(.white).tint(Color(red:0.16,green:0.62,blue:1))
                .focused($focused).disabled(listening)
                .task {
                    // Focus only once the native panel is attached and key.
                    await Task.yield()
                    focused = true
                }
                .onSubmit {
                    guard !listening else { return }
                    voice.issue = ""
                    chat.issue = ""
                    session.start(entry:.typed)
                }
            Button(action:dictate) {
                Image(systemName:chat.nearSpeech ? "waveform" : listening ? "stop.circle.fill" : "mic")
                    .font(.system(size:18,weight:.medium))
                    .foregroundStyle(listening ? Color.red : .white)
                    .frame(width:38,height:38).contentShape(Circle())
            }.buttonStyle(.plain)
                .accessibilityLabel(listening ? "Mute microphone" : "Dictate")
                .help(listening ? "Mute microphone · ⌘D" : "Speak to run · ⌘D")
                .contextMenu {
                    if !listening {VoiceOptions(locale:$voice.locale,inputOnly:$voice.inputOnly)}
                }
        }
        .padding(.leading,20).padding(.trailing,8)
        .frame(width:Self.width,height:Self.height)
        .background {
            ZStack {
                FrostedGlass()
                LinearGradient(colors:[Color(white:0.46).opacity(0.37), Color(white:0.27).opacity(0.46)],
                               startPoint:.top,endPoint:.bottom)
            }.clipShape(Capsule())
        }
        .overlay {
            Capsule().strokeBorder(focused ? Color(red:0.38,green:0.76,blue:1).opacity(0.92) : Color.white.opacity(0.28),
                                   lineWidth:focused ? 2.5 : 1)
                .overlay(Capsule().inset(by:2.5).strokeBorder(.white.opacity(0.19),lineWidth:0.8))
                .allowsHitTesting(false)
        }
    }

    private var result: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text(issue.isEmpty ? (session.answer.isEmpty ? session.caption : "OpenSkyDive") : "Voice").font(.headline).lineLimit(2)
                Spacer()
                Button {
                    voice.issue = ""
                    chat.issue = ""
                    session.clearLog()
                    focused = true
                } label: { Image(systemName:"xmark.circle.fill") }.buttonStyle(.plain).accessibilityLabel("Dismiss")
            }
            let detail = issue.isEmpty ? session.events.last?.detail ?? "" : issue
            if !detail.isEmpty {
                ViewThatFits(in:.vertical) {
                    Text(verbatim:detail).fixedSize(horizontal:false,vertical:true)
                    ScrollView { Text(verbatim:detail) }.frame(height:160)
                }.frame(maxHeight:160).textSelection(.enabled)
            }
            if session.needsAccess || session.phase == .failed || !issue.isEmpty {
                Button("Settings…",action:settings)
            }
        }.padding(16).frame(width:Self.width,alignment:.leading)
            .background(.regularMaterial,in:RoundedRectangle(cornerRadius:18))
    }

    private var taskCard: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                if session.phase == .observing || session.phase == .planning || session.phase == .applying {
                    ProgressView().controlSize(.small)
                }
                Text(session.phase.rawValue).font(.headline)
                Spacer()
                if #available(macOS 26,*), session.supportsLiveTalk {
                    Button(action:dictate) {
                        Image(systemName:chat.nearSpeech ? "waveform" : chat.audio == nil ? "mic" : "stop.circle.fill")
                            .foregroundStyle(chat.audio == nil ? Color.primary : Color.red)
                    }.accessibilityLabel(chat.audio == nil ? "Live Talk" : "End Live Talk")
                }
                Button(session.phase == .paused ? "Resume" : "Pause") {
                    if session.phase == .paused { session.resume() } else { session.pause() }
                }
                Button("Stop",role:.destructive) { Companion.shared.invoke(2) }
            }
            if !chat.issue.isEmpty { Text(chat.issue).foregroundStyle(.orange) }
            if let review = session.review {
                if let launch = session.directOpen {
                    LaunchCard(session:session,launch:launch,id:review.id).id(review.id)
                } else {
                    Decision(session:session,review:review).id(review.id).frame(height:390)
                }
            } else if session.phase == .sharing, let scene = session.scene {
                SharePreview(session:session,scene:scene,id:session.shareID,omitted:$omitted)
                    .id(session.shareID).frame(height:490)
            } else if session.phase == .paused {
                if !session.question.isEmpty { Text(session.question) }
            } else {
                Text(session.caption).lineLimit(2).foregroundStyle(.secondary)
            }
            if session.phase == .paused || (session.usingEdge && [.planning,.observing,.applying].contains(session.phase)) {
                ReplyField(session:session,chat:chat)
            }
        }.padding(16)
            .frame(width:session.directOpen != nil ? 448 : session.review != nil || session.phase == .sharing ? 620 : 370)
            .background(.regularMaterial,in:RoundedRectangle(cornerRadius:22))
            .tint(.sea)
    }
}
