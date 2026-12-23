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
            guard session?.live == true else { reveal?(); return }
            quick = true
            update()
            status?.makeKeyAndOrderFront(nil)
            NotificationCenter.default.post(name:.tandemFocusReply,object:nil)
        }
        if id == 2 {
            quick = false
            NotificationCenter.default.post(name:.tandemStopVoice,object:nil)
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
        if !session.phase.active { conversation.close() }
        guard status == nil else { return }
        let area = screen.visibleFrame
        let panel = ReplyPanel(contentRect:NSRect(x:area.maxX-386,y:area.minY+18,width:368,height:163),
                            styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.level = .floating
        panel.becomesKeyOnlyIfNeeded = false
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView:MiniControls(session:session,chat:conversation,voice:conversation.voice))
        panel.orderFrontRegardless()
        status = panel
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
}

@MainActor final class Conversation: ObservableObject {
    let voice = Voice()
    private let speaker = AVSpeechSynthesizer()
    @Published var reply = ""
    @Published var issue = ""
    @Published var speaking = false
    private var speechID = UUID()
    private var monitor: Task<Void,Never>?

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
        guard !words.isEmpty else { return }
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
        guard !voice.listening else { issue = "Finish dictation before continuing."; return }
        silence()
        do {
            if session.phase.active { try session.redirect(reply) }
            else {
                guard session.draft.isEmpty else { throw Problem("Finish the existing draft first.") }
                session.draft = reply
                session.start()
            }
            reply = ""
            issue = ""
        } catch { issue = error.localizedDescription }
    }
    func close() { voice.stop(); silence(); reply = ""; issue = "" }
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
                    if inside { chat.silence(); if session.phase.active { session.pause() } }
                }
                .onReceive(NotificationCenter.default.publisher(for:.tandemFocusReply)) { _ in focused = true }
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
                Button { if chat.speaking { chat.silence() } else { chat.speak(session.caption) } } label: {
                    Image(systemName:chat.speaking ? "speaker.slash.fill":"speaker.wave.2")
                }.help("Read aloud or silence")
                if session.phase.active {
                    Button { if session.phase == .paused { session.resume() } else { session.pause() } } label: {
                        Image(systemName:session.phase == .paused ? "play.fill" : "pause.fill")
                    }.accessibilityLabel(session.phase == .paused ? "Resume" : "Pause")
                    Button("Stop",role:.destructive) { session.stop() }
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
            HStack {
                Button { chat.talk(session) } label: {
                    Image(systemName:voice.listening ? "stop.circle.fill":"mic.fill")
                        .foregroundStyle(voice.listening ? Color.red : .sea)
                }.help("Talk · listen while reading aloud. Dictation stays in the draft.")
                ReplyField(session:session,chat:chat)
            }
            Text(!chat.issue.isEmpty ? chat.issue : !voice.issue.isEmpty ? voice.issue :
                 (voice.listening ? "Listening locally · click mic to finish" : "Replies replan · approvals stay in Tandem"))
                .foregroundStyle(.secondary).font(.caption).lineLimit(1)
        }.padding(13).frame(width:368,height:163).background(.regularMaterial,in:RoundedRectangle(cornerRadius:18))
            .onChange(of:voice.transcript) { _,words in chat.receive(words,session:session) }
            .onReceive(NotificationCenter.default.publisher(for:.tandemStopVoice)) { _ in chat.close() }
    }
}

extension Notification.Name {
    static let tandemFocusReply = Notification.Name("TandemFocusReply")
    static let tandemStopVoice = Notification.Name("TandemStopVoice")
}
