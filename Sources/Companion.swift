import SwiftUI
import AVFoundation
import Carbon.HIToolbox

@MainActor
final class Companion {
    static let shared = Companion()
    private var registrations: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private var status: NSPanel?
    let conversation = Conversation()
    private var quick = false
    private var reveal: (() -> Void)?
    var quickEntry: (() -> Void)?
    private weak var session: Session?
    private let signature: OSType = 0x544E444D

    func install(for session: Session, reveal: @escaping () -> Void) {
        self.session = session
        self.reveal = reveal
        guard handler == nil else { return }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let result = GetEventParameter(event,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),
                                           nil,MemoryLayout<EventHotKeyID>.size,nil,&key)
            guard result == noErr, key.signature == 0x544E444D else { return OSStatus(eventNotHandledErr) }
            let id = key.id
            Task { @MainActor in Companion.shared.invoke(id) }
            return noErr
        },1,&type,nil,&handler)
        guard result == noErr else { return }
        for (index,code) in [kVK_Space, kVK_ANSI_Period, kVK_Return].enumerated() {
            var reference: EventHotKeyRef?
            let id = EventHotKeyID(signature:signature,id:UInt32(index+1))
            if RegisterEventHotKey(UInt32(code),UInt32(controlKey | optionKey | cmdKey),id,
                                   GetApplicationEventTarget(),0,&reference) == noErr, let reference {
                registrations.append(reference)
            }
        }
        session.hotKeysReady = registrations.count == 3
    }

    func invoke(_ id: UInt32) {
        if id == 1 { reveal?() }
        if id == 3 {
            if let quickEntry { quickEntry(); return }
            guard session?.live == true else { reveal?(); return }
            quick = true
            update()
            status?.makeKeyAndOrderFront(nil)
            NotificationCenter.default.post(name:.openskydiveFocusReply,object:nil)
        }
        if id == 2 {
            NotificationCenter.default.post(name:Notification.Name("OpenSkyDiveStopReader"),object:nil)
            ScreenInk.shared.finish()
            quick = false
            NotificationCenter.default.post(name:.openskydiveStopVoice,object:nil)
            conversation.close()
            session?.stop()
            dismissReply()
        }
    }

    func update() {
        if session?.phase.active == true || session?.live != true { quick = false }
        guard let session, session.live, quick || session.phase.active || !session.answer.isEmpty, let screen = NSScreen.main else {
            conversation.close()
            status?.orderOut(nil)
            status = nil
            return
        }
        if !session.phase.active && !quick { conversation.close() }
        if session.live && session.webMode && session.browser.manual { conversation.close() }
        conversation.progress(session)
        guard status == nil else { return }
        let area = screen.visibleFrame
        let panel = ReplyPanel(contentRect:NSRect(x:area.maxX-386,y:area.minY+18,width:368,height:194),
                            styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.onEntrySwitch = { [weak self] in self?.switchEntry() }
        panel.level = .floating
        panel.becomesKeyOnlyIfNeeded = false
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView:MiniControls(session:session,chat:conversation,voice:conversation.voice,desk:session.browser))
        panel.orderFrontRegardless()
        status = panel
    }

    private func switchEntry() {
        guard let session, session.live, !session.browser.manual, let panel = status, panel.isVisible else { return }
        if conversation.audio != nil || conversation.voice.listening {
            conversation.disconnect()
            conversation.voice.stop()
            conversation.silence()
            if session.phase.active { session.pause() }
            NotificationCenter.default.post(name:.openskydiveFocusReply,object:nil)
        } else if #available(macOS 26,*), session.supportsLiveTalk {
            panel.makeFirstResponder(nil)
            conversation.begin(session)
        } else {
            conversation.talk(session)
        }
    }

    func dismissReply() {
        quick = false
        conversation.close()
        status?.orderOut(nil)
        status = nil
    }

    var showing: Bool { status?.isVisible == true }
}

private final class ReplyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var onEntrySwitch: (() -> Void)?
    private var firstEscape: TimeInterval?

    // Only events addressed to this panel. No global keyboard monitor.
    override func sendEvent(_ event:NSEvent) {
        if event.type == .keyDown && !event.isARepeat {
            let modifiers = event.modifierFlags.intersection([.command,.option,.control,.shift])
            if modifiers.isEmpty && event.keyCode == UInt16(kVK_Escape) {
                if let firstEscape, (0...1).contains(event.timestamp-firstEscape) {
                    self.firstEscape = nil
                    Companion.shared.invoke(2)
                } else { firstEscape = event.timestamp }
                return
            }
            firstEscape = nil
            if modifiers == [.command], event.keyCode == UInt16(kVK_ANSI_D) {
                onEntrySwitch?()
                return
            }
        }
        super.sendEvent(event)
    }
}

@MainActor final class Conversation: ObservableObject {
    let voice = Voice()
    weak var composer: Voice?
    private let speaker = AVSpeechSynthesizer()
    @Published var reply = ""
    @Published var issue = ""
    @Published var speaking = false
    private var speechID = UUID()
    private var monitor: Task<Void,Never>?
    @Published private(set) var audio: Duplex?
    @Published private(set) var ready = false
    @Published private(set) var nearSpeech = false
    @Published private(set) var silentInput = false
    var listeningHint:String {
        if silentInput {
            return voice.locale.language.languageCode?.identifier=="zh" ? "未收到声音，请检查输入设备" : "No sound · check input"
        }
        if audio?.inputOnly==true {return "Listening · mic only"}
        return voice.locale.language.languageCode?.identifier=="zh" ? "正在听 · 中文" : "Listening…"
    }
    private var settling:Task<Void,Never>?
    private var interruptedApply:UUID?
    private var deadline: Task<Void,Never>?
    private var awaitingCommand = false
    private var lastWasFinal = false
    private var commands = false
    private var startingDraft = ""
    private var inputBaseline: DesktopActivity?
    private var reuseGrant = false
    private var heardRevision: UUID?
    private var previousCue = ""
    private var collected = ""
    private var hearing = false

    private func prepare(_ session:Session, commands:Bool) -> Duplex? {
        guard audio == nil, !voice.listening, session.live, session.supportsLiveTalk,
              !session.browser.manual, composer?.listening != true else { return nil }
        guard reply.isEmpty else { issue = "Finish or clear the current reply first."; return nil }
        silence()
        issue = ""
        if let composer {
            voice.locale=composer.locale
            voice.inputOnly=composer.inputOnly
        }
        self.commands = commands
        let duplex = Duplex()
        audio = duplex
        return duplex
    }

    // Reserve the stream before yielding so hide, mute and sleep can cancel
    // even if the task has not yet reached the audio engine.
    @available(macOS 26,*)
    func begin(_ session:Session, commands:Bool = false) {
        guard let duplex = prepare(session,commands:commands) else { return }
        Task { await start(duplex, session:session, offline:nil) }
    }

    @available(macOS 26,*)
    func connect(_ session:Session, offline:AVAudioFormat, commands:Bool = false) async {
        guard let duplex = prepare(session,commands:commands) else { return }
        await start(duplex, session:session, offline:offline)
    }

    @available(macOS 26,*)
    private func start(_ duplex:Duplex, session:Session, offline:AVAudioFormat?, fallback:Bool=false) async {
        guard audio === duplex else { return }
        duplex.onVoice = { [weak self,weak duplex,weak session] speaking in
            guard let self,let duplex,self.audio === duplex else{return}
            self.nearSpeech=speaking
            session?.nearSpeech=speaking
        }
        duplex.onSilentInput = { [weak self,weak duplex] silent in
            guard let self,let duplex,self.audio === duplex else {return}
            self.silentInput=silent
        }
        duplex.onFault = { [weak self,weak duplex,weak session] reason in
            guard let self, let duplex, self.audio === duplex else { return }
            if self.ready { session?.pause() }
            if let session { self.muteForTyping(session) } else { self.close() }
            self.issue = reason
        }
        duplex.onWords = { [weak self,weak session,weak duplex] text,final in
            guard let self, let session, let duplex, self.audio === duplex else { return }
            self.heard(text,final:final,session:session)
        }
        duplex.onTurnEnd = { [weak self,weak session,weak duplex] in
            guard let self, let session, let duplex, self.audio === duplex else { return }
            self.finishTurn(session)
        }
        do {
            try await duplex.start(locale:voice.locale,offline:offline,inputOnly:fallback || voice.inputOnly)
            guard audio === duplex else { duplex.stop(); return }
            guard !session.browser.manual, session.supportsLiveTalk, session.live else { disconnect(); return }
            ready = true
            if offline == nil { progress(session) }
            deadline = Task { [weak self,weak session,weak duplex] in
                do { try await Task.sleep(for:.seconds(600)) } catch { return }
                guard let self,let session,let duplex,self.audio === duplex else {return}
                self.muteForTyping(session)
                self.issue="Listening ended after 10 minutes. Tap the mic to restart."
            }
        } catch {
            duplex.stop()
            if audio === duplex {
                // Only retry startup within the original, still-active mic
                // request. A cancelled request or offline test never opens I/O.
                if error is Duplex.DeviceUnavailable,offline==nil,!fallback,!voice.inputOnly,
                   !Task.isCancelled,session.supportsLiveTalk {
                    let direct=Duplex()
                    audio=direct
                    await start(direct,session:session,offline:nil,fallback:true)
                    return
                }
                disconnect()
                issue = (error as? Problem)?.message ?? "Cannot start voice input. Check your microphone and voice language in Settings."
            }
        }
    }

    func disconnect() {
        settling?.cancel()
        settling=nil
        interruptedApply=nil
        nearSpeech=false
        silentInput=false
        deadline?.cancel()
        audio?.stop()
        audio = nil
        ready = false
        hearing = false
        heardRevision = nil
        inputBaseline = nil
        startingDraft = ""
        awaitingCommand = false
        lastWasFinal = false
        commands = false
        reuseGrant = false
        collected = ""
        previousCue = ""
    }

    func muteForTyping(_ session:Session) {
        let words = reply.trimmingCharacters(in:.whitespacesAndNewlines)
        if hearing && awaitingCommand && !session.phase.active && session.draft == startingDraft,
           !words.isEmpty, !Policy.sensitive(words) {
            session.draft = startingDraft.isEmpty ? words : startingDraft + " " + words
        }
        if session.phase == .paused { disconnect(); silence() }
        else { close() }
    }

    func progress(_ session:Session) {
        if audio != nil && !session.supportsLiveTalk { disconnect(); return }
        guard ready, let audio, !hearing, !nearSpeech, reply.isEmpty else { return }
        let cue:String
        let zh = voice.locale.language.languageCode?.identifier == "zh"
        switch session.phase {
        case .reviewing:
            if let review = session.review, review.proposal.operation == .choose,
               let choice = review.proposal.text, choice.count <= 48 {
                cue = zh ? "准备在\(review.item.label)中选择\(choice)，请在窗口中确认。"
                         : "Ready to select \(choice) in \(review.item.label). Please confirm in OpenSkyDive."
            } else { cue = (zh ? "请核对下一步。" : "Review in OpenSkyDive. ") + session.caption }
        case .sharing: cue = zh ? "请确认我可以查看的内容。" : "Check what I can see in OpenSkyDive."
        case .paused: cue = session.question.isEmpty ? (zh ? "已暂停。" : "Paused.") : session.question
        case .finished, .unverified, .delivered:
            guard commands, !session.answer.isEmpty, session.answer.count <= 240,
                  !Policy.sensitive(session.answer) else { return }
            cue = session.answer
        case .planning where session.automatic && session.steps % 5 == 0:
            if zh { cue = session.steps == 0 ? "正在处理。" : "已完成\(session.steps)步。" }
            else { cue = session.steps == 0 ? "Working." : "Completed \(session.steps) steps." }
        default: return
        }
        if previousCue != cue { previousCue = cue; audio.speak(cue) }
    }

    static func normalized(_ text:String) -> String {
        text.lowercased().replacingOccurrences(of:"暫停",with:"暂停")
            .replacingOccurrences(of:"繼續",with:"继续").replacingOccurrences(of:"執行",with:"执行")
            .replacingOccurrences(of:"別動",with:"别动").components(separatedBy:.punctuationCharacters.union(.whitespacesAndNewlines))
            .filter { !$0.isEmpty }.joined(separator:" ")
    }

    static func isStop(_ text:String) -> Bool {
        let normalized = normalized(text).replacingOccurrences(of:"^(请|麻烦)\\s*",with:"",options:.regularExpression)
        let stops = ["停","停下","停止","停一下","别动","取消","结束任务","停止操作","算了","别做了","停停停",
                     "stop","stop now","stop it","cancel","cancel that","never mind","abort"]
        let words = normalized.split(separator:" ").map(String.init).filter { !["please","请","openskydive"].contains($0) }
        return stops.contains(words.joined(separator:" ")) ||
            ((2...3).contains(words.count) && Set(words).count == 1 && stops.contains(words[0]))
    }

    private var pauseHeard=false
    static func isPause(_ text:String) -> Bool {
        let words=normalized(text)
        return ["pause","wait","please pause","hold on","pause for a moment","暂停","请暂停","等等","等一下","先暂停","稍等一下"].contains(words)
    }

    private func heard(_ text:String, final:Bool, session:Session) {
        if session.browser.manual || !session.supportsLiveTalk || !session.live { close(); return }
        // A stop may interrupt immediately. No positive action ever runs from
        // an interim transcript, even when the recognizer pauses mid-sentence.
        if Self.isStop(text) { ScreenInk.shared.finish(); session.stop(); close(); return }
        if !hearing {
            pauseHeard=false
            settling?.cancel()
            interruptedApply = [.applying,.pausing].contains(session.phase) ? session.taskID : nil
            reuseGrant = session.automatic && session.phase != .applying
            awaitingCommand = commands && !session.phase.active
            startingDraft = session.draft
            inputBaseline = DesktopActivity()
            hearing = true
            if session.phase.active { session.pause() }
            heardRevision = session.revision
        }
        if Self.isPause(text) { pauseHeard=true }
        reply = collected + text
        lastWasFinal = final
        if final { collected = reply + " " }
    }

    private func finishTurn(_ session:Session) {
        guard hearing, ready else { return }
        let interrupted=interruptedApply
        interruptedApply=nil
        let words = collected.trimmingCharacters(in:.whitespacesAndNewlines)
        let command = Self.normalized(words)
        let grant = reuseGrant
        hearing = false
        reuseGrant = false
        collected = ""
        reply = ""
        guard session.supportsLiveTalk, session.live, !session.browser.manual else {return}
        if let interrupted {
            guard interrupted==session.taskID,[.pausing,.paused].contains(session.phase) else {return}
        } else if session.revision != heardRevision {return}
        guard lastWasFinal, !command.isEmpty, !Policy.sensitive(words) else {
            issue = "Incomplete or private speech. Please try again."
            return
        }
        if Self.isStop(words) { ScreenInk.shared.finish(); session.stop(); close(); return }
        if pauseHeard || Self.isPause(words) { progress(session); return }
        if ["yes","ok","approve","确认","同意","好","确定","执行"].contains(command) {
            issue = "Voice cannot approve a pending action."
            return
        }
        if let interrupted,session.phase == .pausing {
            // The driver is still unwinding. Keep this completed turn immutable.
            // A new utterance or keyboard takeover cancels this continuation.
            settling=Task { [weak self,weak session] in
                for _ in 0..<60 {
                    do {try await Task.sleep(for:.milliseconds(50))} catch {return}
                    guard let self,let session,self.ready,session.taskID==interrupted else{return}
                    if session.phase == .pausing {continue}
                    guard session.phase == .paused,session.supportsLiveTalk else {return}
                    do {
                        try session.redirect(words,continueLocal:false,entry:.spoken)
                        self.issue=""
                    } catch { self.issue=error.localizedDescription }
                    return
                }
                self?.disconnect()
                self?.issue="Check the last action before continuing."
            }
            return
        }
        if awaitingCommand {
            guard !session.phase.active, session.draft == startingDraft else { return }
            guard startingDraft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
                // Never auto-execute fragments already sitting in the editor.
                session.draft = startingDraft + " " + words
                disconnect()
                return
            }
            issue = ""
            session.draft = words
            session.start(entry:.spoken, since:inputBaseline)
        } else if session.phase == .paused {
            do {
                try session.redirect(words,continueLocal:grant,entry:.spoken)
                issue = ""
            } catch { issue = error.localizedDescription }
        } else if !commands { reply = words }
    }

    func speak(_ text:String, render: ((AVAudioBuffer)->Void)? = nil) {
        silence()
        guard !Policy.sensitive(text), !text.isEmpty else { issue = "Read this reply on screen."; return }
        let line = AVSpeechUtterance(string:String(text.prefix(400)))
        line.voice = AVSpeechSynthesisVoice(language:text.range(of:"[一-龥]",options:.regularExpression) == nil ? "en-US":"zh-CN")
        speaking = true
        let token = speechID
        if let render {
            speaker.write(line,toBufferCallback:render)
        } else { speaker.speak(line) }
        monitor = Task { [weak self] in
            try? await Task.sleep(for:.milliseconds(350))
            while self?.speaker.isSpeaking == true && !Task.isCancelled {
                try? await Task.sleep(for:.milliseconds(120))
            }
            if self?.speechID == token { self?.speaking = false }
        }
    }

    func silence() {
        speechID = UUID()
        monitor?.cancel()
        speaker.stopSpeaking(at:.immediate)
        speaking = false
    }

    func talk(_ session:Session) {
        guard audio == nil, !session.browser.manual, composer?.listening != true else { return }
        if voice.listening { voice.end(); silence(); return }
        voice.refresh()
        guard voice.speech, voice.mic else { issue = "Enable speech and microphone in Setup first."; return }
        issue = ""
        let prompt = session.caption
        if session.phase.active { session.pause() }
        voice.start(duplex:true)
        if voice.listening { speak(prompt) }
    }

    func receive(_ words:String, session:Session) {
        guard !words.isEmpty, !session.browser.manual else { return }
        silence()
        if session.phase.active { session.pause() }
        if ["stop","停止","停止。","stop."].contains(words.lowercased()) {
            session.stop()
            close()
            return
        }
        reply = words
    }

    func send(_ session:Session) {
        disconnect()
        guard !voice.listening else { issue = "Finish dictation before continuing."; return }
        silence()
        do {
            if session.phase.active { try session.redirect(reply,entry:.typed) }
            else {
                guard session.draft.isEmpty else { throw Problem("Finish the existing draft first.") }
                session.draft = reply
                session.start(entry:.typed)
            }
            reply = ""
            issue = ""
        } catch { issue = error.localizedDescription }
    }
    func close() { disconnect(); voice.stop(); silence(); reply = ""; issue = "" }
}

struct ReplyField: View {
    @ObservedObject var session: Session
    @ObservedObject var chat: Conversation
    @FocusState private var focused: Bool
    var body: some View {
        HStack {
            TextField("Reply or change direction…",text:$chat.reply)
                .textFieldStyle(.roundedBorder).focused($focused)
                .onChange(of:focused) { _,inside in
                    if inside { chat.disconnect(); chat.silence(); if session.phase.active { session.pause() } }
                }
                .onReceive(NotificationCenter.default.publisher(for:.openskydiveFocusReply)) { _ in focused = true }
                .onSubmit { chat.send(session) }
            Button { chat.send(session) } label: { Image(systemName:"arrow.up.circle.fill").font(.title2) }
                .disabled(chat.reply.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ||
                          (session.phase.active && session.phase != .paused))
                .buttonStyle(.plain).accessibilityLabel("Replan with reply")
        }
    }
}

private struct MiniControls: View {
    @ObservedObject var session: Session
    @ObservedObject var chat: Conversation
    @ObservedObject var voice: Voice
    @ObservedObject var desk: WebDesk
    @State private var shown = ""
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        VStack(alignment:.leading,spacing:7) {
            HStack(spacing:9) {
                Button { Companion.shared.invoke(1) } label: {
                    Label(session.automatic ? "Auto · "+session.phase.rawValue : session.phase.rawValue,
                          systemImage:"paperplane.fill").foregroundStyle(Color.sea).fontWeight(.semibold)
                }.buttonStyle(.plain)
                Spacer()
                Button {
                    if let audio = chat.audio {
                        if audio.speaking { audio.silence() } else { audio.speak(session.caption) }
                    } else if chat.speaking { chat.silence() } else { chat.speak(session.caption) }
                } label: {
                    Image(systemName:chat.speaking ? "speaker.slash.fill":"speaker.wave.2")
                }.help("Read aloud or silence")
                if session.phase.active {
                    Button {
                        chat.disconnect()
                        if session.phase == .paused { session.resume() } else { session.pause() }
                    } label: {
                        Image(systemName:session.phase == .paused ? "play.fill" : "pause.fill")
                    }.accessibilityLabel(session.phase == .paused ? "Resume" : "Pause")
                    Button("Stop",role:.destructive) { Companion.shared.invoke(2) }
                        .help("Stop task and microphone · double Esc in the reply panel")
                } else { Button("Close") { Companion.shared.dismissReply() } }
            }
            Text(shown).lineLimit(2).frame(maxWidth:.infinity,minHeight:35,alignment:.leading)
                .help(session.caption).accessibilityLabel(session.caption)
                .task(id:session.caption) {
                    let words = String(session.caption.prefix(140))
                    if reduced { shown = words; return }
                    shown = ""
                    for c in words {
                        guard !Task.isCancelled else { return }
                        shown.append(c)
                        try? await Task.sleep(for:.milliseconds(12))
                    }
                }
            if desk.manual {
                Label("Private sign-in · microphone off",systemImage:"lock.fill").font(.caption)
            } else if #available(macOS 26,*), session.supportsLiveTalk {
                HStack {
                    Button {
                        if chat.audio != nil { chat.disconnect() }
                        else { chat.begin(session) }
                    } label: {
                        Label(chat.audio == nil ? "Live Talk" : "End Live Talk",systemImage:"waveform")
                            .foregroundStyle(chat.audio == nil ? Color.sea : .red)
                    }.disabled(voice.listening)
                        .help("Switch between voice and typing with ⌘D in this panel")
                    Text(chat.audio == nil ? (chat.composer?.inputOnly==true ? "Mic only" : "Mic + read aloud · auto-replan") : (chat.ready ? chat.listeningHint : "Starting audio…"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button { chat.talk(session) } label: {
                    Image(systemName:voice.listening ? "stop.circle.fill":"mic.fill")
                        .foregroundStyle(voice.listening ? Color.red : .sea)
                }.disabled(chat.audio != nil || desk.manual).help("Talk · listen while reading aloud. Dictation stays in the draft.")
                ReplyField(session:session,chat:chat).disabled(desk.manual)
            }
            Text(!chat.issue.isEmpty ? chat.issue : !voice.issue.isEmpty ? voice.issue :
                 (voice.listening ? "Listening locally · click mic to finish" : "⌘D voice / type · Esc twice to stop · Review in OpenSkyDive"))
                .foregroundStyle(.secondary).font(.caption).lineLimit(1)
        }.padding(13).frame(width:368,height:194).background(.regularMaterial,in:RoundedRectangle(cornerRadius:18))
            .onChange(of:voice.transcript) { _,words in chat.receive(words,session:session) }
            .onReceive(NotificationCenter.default.publisher(for:.openskydiveStopVoice)) { _ in chat.close() }
    }
}

extension Notification.Name {
    static let openskydiveFocusReply = Notification.Name("OpenSkyDiveFocusReply")
    static let openskydiveStopVoice = Notification.Name("OpenSkyDiveStopVoice")
}
