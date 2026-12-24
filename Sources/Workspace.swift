import SwiftUI
import UniformTypeIdentifiers

struct Workspace: View {
    @ObservedObject var session: Session
    @StateObject private var voice = Voice()
    @State private var omitted = Set<Int>()
    @State private var setup = false
    @State private var prefix = ""
    @FocusState private var typing: Bool

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(session: session, voice: voice, setup: $setup)
            Divider()
            VStack(spacing: 0) {
                header
                Divider()
                if session.events.isEmpty { welcome } else { timeline }
                if let review = session.review, let launch = session.directOpen {
                    LaunchCard(session: session, launch: launch, id: review.id).id(review.id)
                        .padding(.horizontal, 26).padding(.bottom, 24)
                } else if let review = session.review {
                    Decision(session: session, review: review).id(review.id).padding(.horizontal, 26).padding(.bottom, 18)
                } else if session.phase == .sharing, let scene = session.scene {
                    SharePreview(session: session, scene: scene, id: session.shareID, omitted: $omitted).id(session.shareID).padding(.horizontal, 26).padding(.bottom, 18)
                } else if session.phase == .paused && session.live {
                    VStack(alignment:.leading) {
                        Text(session.question.isEmpty ? "Continue with a correction" : session.question)
                        ReplyField(session:session,chat:Companion.shared.conversation)
                    }.padding(22)
                } else if !session.phase.active {
                    composer
                } else {
                    HStack {
                        if session.phase != .paused { ProgressView().controlSize(.small) }
                        Text(progress).foregroundStyle(.secondary)
                        Spacer()
                    }.padding(24)
                }
            }
        }.background(Color.canvas).tint(.sea).frame(minWidth: 950, minHeight: 670)
            .sheet(isPresented: $setup) { Setup(session: session, voice: voice) }
            .onAppear { Companion.shared.conversation.composer = voice }
            .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
                if session.live { voice.refresh() }
            }
            .onChange(of:voice.locale,initial:true) { _, locale in Companion.shared.conversation.voice.locale = locale }
            .onChange(of:session.provider.local) { _,_ in Companion.shared.conversation.close() }
            .onChange(of:session.webMode) { _,_ in Companion.shared.conversation.close() }
            .onChange(of: voice.transcript) { _, words in session.draft = prefix + words }
            .onChange(of:session.activeTarget) { _,_ in omitted.removeAll() }
            .onChange(of:session.stage) { _,_ in omitted.removeAll() }
            .onChange(of: session.phase) { _,phase in
                if !phase.active { omitted.removeAll() }
                Companion.shared.update()
            }
            .onChange(of:session.answer) { _,_ in Companion.shared.update() }
            .onReceive(NotificationCenter.default.publisher(for:.tandemStopVoice)) { _ in voice.stop() }
            .onChange(of:session.live) { _,_ in Companion.shared.dismissReply() }
            .onDisappear { voice.stop(); session.stop(); Companion.shared.dismissReply() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                voice.stop()
                session.stop()
            }
    }

    var progress: String {
        switch session.phase {
        case .observing where session.longRun && session.webMode: return "Checking the page and waiting for updates…"
        case .observing: return "Reading the current window…"
        case .planning: return session.live ? "Waiting for \(session.provider.display)…" : "Checking the practice note…"
        case .stopping, .pausing: return "Waiting for the current action to settle…"
        case .applying: return "Checking the target and applying your decision…"
        default: return "Paused. Resume to check the window again."
        }
    }

    var header: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Circle().fill(voice.listening ? Color.red : session.phase == .failed ? .orange : .sea).frame(width: 8, height: 8)
                Text(voice.finishing ? "Transcribing" : voice.listening ? "Listening" : session.phase.rawValue).fontWeight(.semibold)
            }.padding(.horizontal, 12).padding(.vertical, 7).background(Color.wash, in: Capsule())
            if session.automatic { Label("Auto",systemImage:"forward.fill").foregroundStyle(Color.sea) }
            if session.directOpen == nil && (session.phase.active || session.steps > 0) {
                Text("\(session.steps)/\(session.maxSteps) actions" + (session.live ? " · \(session.calls)/\(session.maxCalls) calls" : "")).monospacedDigit().foregroundStyle(.secondary)
            }
            Spacer()
            if session.phase.active {
                let paused = session.phase == .paused
                Button(paused ? "Resume" : "Pause", systemImage: paused ? "play.fill" : "pause.fill") {
                    if paused { session.resume() } else { session.pause() }
                }.keyboardShortcut("p", modifiers: [.command, .shift])
                Button("Stop", systemImage: "stop.fill", role: .destructive) { session.stop() }
                    .keyboardShortcut(".", modifiers: .command)
            } else if !session.events.isEmpty {
                Button("Clear history", systemImage: "trash") { session.clearLog() }.buttonStyle(.plain).foregroundStyle(.secondary)
            } else {
                Label("You control approval", systemImage: "checkmark.shield").foregroundStyle(.secondary)
            }
        }.controlSize(.large).padding(.horizontal, 26).padding(.top, 22).padding(.bottom, 18)
    }

    var welcome: some View {
        VStack(alignment: .leading, spacing: 12) {
            Spacer()
            Image(systemName: session.live ? "macwindow" : "paperplane.fill")
                .font(.system(size: 27, weight: .medium)).foregroundStyle(Color.sea)
                .frame(width: 58, height: 58).background(Color.wash, in: RoundedRectangle(cornerRadius: 18))
            Text(session.live ? "What should I do?" : "Try a practice run")
                .font(.system(size: 30, weight: .bold, design: .rounded))
            Text(session.startingFromRequest ? "Tell me which app or browser to use. You’ll see what will open before anything happens." :
                    session.live && session.webMode ? "Open a website or try the offline sample. Tell Tandem what to find or change." : session.live ? "Choose an app and describe a goal. Review its window data before sharing it with your model." :
                    "Pick a sample or write your own note. You’ll see each proposed change before it happens.")
                .font(.system(size: 15)).foregroundStyle(.secondary).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            Spacer().frame(height: 8)
            if session.live && session.webMode {
                sample("line.3.horizontal.decrease","Expand Catalog, then expand Filters. Choose West in Region. Then press Show stock.")
            } else if session.startingFromRequest {
                sample("safari", "Open https://www.apple.com in Safari")
                sample("app", "Open Calculator")
            } else if session.live {
                sample("eye", "Describe the controls in this window.")
                if session.destinations.isEmpty {
                    sample("photo", "Describe the layout and key visual elements in this window.")
                } else {
                    sample("arrow.triangle.swap", "Summarize this window in one sentence and write it in the next app’s document.")
                }
            } else {
                sample("pencil.line", "Weekend plans: Hike at sunrise, then brunch.")
                sample("text.append", "Append Bring a camera and a picnic blanket.")
                sample("character.cursor.ibeam", "Rename Saturday adventures")
            }
            Spacer()
        }.frame(maxWidth: 510, maxHeight: .infinity, alignment: .leading).padding(.horizontal, 32)
    }

    private func sample(_ icon: String, _ text: String) -> some View {
        Button {
            session.draft = text
            typing = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).foregroundStyle(Color.sea).frame(width: 20)
                Text(text).multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "arrow.up.left").foregroundStyle(.tertiary)
            }.padding(.horizontal, 15).frame(minHeight: 44).panel(radius: 11).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(voice.listening)
    }

    var timeline: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 19) {
                    ForEach(session.events) { event in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: event.symbol).foregroundStyle(Color.sea)
                                .frame(width: 29, height: 29).background(Color.wash, in: Circle())
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(event.title).fontWeight(.semibold)
                                    Spacer()
                                    Text(event.time, format: .dateTime.hour().minute().second()).font(.caption).foregroundStyle(.tertiary)
                                }
                                if !event.detail.isEmpty { Text(event.detail).foregroundStyle(.secondary).lineSpacing(2) }
                            }.textSelection(.enabled)
                        }.id(event.id)
                    }
                }.padding(26)
            }.onChange(of: session.events.count) { _, _ in
                if let last = session.events.last { scroll.scrollTo(last.id, anchor: .bottom) }
            }
        }.frame(maxHeight: .infinity)
    }

    var composer: some View {
        VStack(spacing: 10) {
            if session.needsAccess {
                HStack {
                    Button("Review permissions",systemImage:"hand.raised") { setup = true }
                    Button("Use private web workspace") { session.switchWorkspace(live:true, web:true) }
                    Spacer()
                }
            }
            if !voice.issue.isEmpty { Text(voice.issue).foregroundStyle(.orange) }
            VStack(spacing: 12) {
                TextField(voice.listening ? "Listening…" : session.live ? "Describe a task…" : "Write a note or give a practice command…",
                          text: $session.draft, axis: .vertical)
                    .font(.system(size: 15)).lineLimit(2...4).textFieldStyle(.plain).focused($typing)
                    .disabled(voice.listening)
                HStack {
                    Button {
                        if voice.listening { voice.end(); return }
                        guard !session.browser.manual else { voice.issue = "Finish private sign-in before using the microphone."; return }
                        Companion.shared.conversation.close()
                        voice.refresh()
                        guard voice.mic && voice.speech else { setup = true; return }
                        prefix = session.draft + (session.draft.isEmpty ? "" : " ")
                        voice.start()
                    } label: {
                        Label(voice.finishing ? "Cancel" : voice.listening ? "End dictation" : "Dictate", systemImage: voice.listening ? "stop.circle.fill" : "mic.fill")
                            .foregroundStyle(voice.listening ? Color.red : .sea).padding(7)
                    }.buttonStyle(.plain)
                    Spacer()
                    Menu {
                        Picker("Voice language",selection:$voice.locale) {
                            Text("System").tag(Locale.current)
                            ForEach(["en_US","zh_CN"].filter { Locale(identifier:$0) != Locale.current },id:\.self) { code in
                                Text(Locale.current.localizedString(forIdentifier:code) ?? code).tag(Locale(identifier:code))
                            }
                        }
                        if #available(macOS 26,*) {
                            Button("Transcribe local audio…") {
                                let panel = NSOpenPanel()
                                panel.allowedContentTypes = [.audio]
                                if panel.runModal() == .OK, let url = panel.url {
                                    prefix = session.draft + (session.draft.isEmpty ? "" : " ")
                                    voice.load(url)
                                }
                            }
                        }
                    } label: { Image(systemName:"waveform") }
                        .menuStyle(.borderlessButton).frame(width:42).disabled(voice.listening)
                        .help("Voice language and local audio")
                    Text("⌘ ↩").foregroundStyle(.tertiary)
                    Button(session.startingFromRequest ? "Preview" : session.live ? "Inspect" : "Run demo", systemImage: "arrow.up") { session.start() }
                        .keyboardShortcut(.return, modifiers: .command).buttonStyle(Solid())
                        .disabled(voice.listening || session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.padding(15).panel(radius: 17).shadow(color: .black.opacity(0.04), radius: 8, y: 3)
            Text(session.startingFromRequest ? "Preview locally. Nothing opens until you confirm." :
                    session.live && session.webMode ? "Inspect previews page controls from the open web workspace." : session.live ? (session.navigate && session.target == nil ? "Inspect previews the app list. Opening an app needs approval." : "Inspect reads the selected window locally first.") : "Demo uses simple commands. Nothing leaves this Mac.")
                .font(.callout).foregroundStyle(.secondary)
        }.padding(.horizontal, 26).padding(.bottom, 20)
    }
}

struct LaunchCard: View {
    @ObservedObject var session: Session
    let launch: DirectOpen
    let id: UUID
    @State private var armed = false

    var body: some View {
        let zh = session.taskText.range(of:#"\p{Han}"#,options:.regularExpression) != nil
        let name = launch.app.name
        VStack(alignment:.leading,spacing:14) {
            HStack(spacing:12) {
                Image(nsImage:NSWorkspace.shared.icon(forFile:launch.app.url.path))
                    .resizable().frame(width:42,height:42)
                VStack(alignment:.leading,spacing:4) {
                    Text(name).font(.title3.bold())
                    Text(verbatim:launch.app.url.path).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let page = launch.page {
                Text(verbatim:page.absoluteString).font(.system(.body,design:.monospaced))
                    .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                    .padding(12).frame(maxWidth:.infinity,alignment:.leading).panel()
                if launch.inferredHandle {
                    Label(zh ? "按频道名推测了 @账号，尚未核实。请先核对网址。" : "The @handle is inferred from the channel name. Check the address before opening.",systemImage:"info.circle")
                        .fixedSize(horizontal:false,vertical:true)
                }
            }
            if let search = launch.search {
                Text(search.fillOnly ? (zh ? "只填入搜索框，不提交" : "Fill without submitting") :
                     (zh ? "在网站搜索" : "Search on site"))
                Text(verbatim:search.term).textSelection(.enabled)
                Text(zh ? "本机核对页面和搜索框。网站可能接收输入联想。" :
                     "Checks the page and field locally. The site may receive suggestions as you type.").foregroundStyle(.secondary)
            } else {
                Text(zh ? "只打开一次，不读取窗口，也不会把请求发送给模型。" :
                        "Opens once. No window access or model call.").foregroundStyle(.secondary)
            }
            HStack {
                Button(zh ? "返回修改" : "Edit request") { session.stop(rejected:true) }
                Spacer()
                Button(zh ? (launch.page == nil ? "打开 " : "用 ") + name + (launch.page == nil ? "" : " 打开") :
                        (launch.page == nil ? "Open " : "Open in ") + name) {
                    session.approve(id,confirmed:true)
                }.buttonStyle(Solid()).disabled(!armed)
            }
        }.padding(20).panel(Color.wash)
        .task(id:id) {
            do { try await Task.sleep(for:.seconds(max(0.45,NSEvent.doubleClickInterval))) } catch { return }
            armed = true
        }
    }
}
