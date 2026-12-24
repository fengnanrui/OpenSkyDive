import SwiftUI
import UniformTypeIdentifiers

struct Sidebar: View {
    @ObservedObject var session: Session
    @ObservedObject var voice: Voice
    @Binding var setup: Bool
    @State private var picking = false
    @State private var pickerIssue = ""
    @State private var apps: [Target] = []

    var locked: Bool { session.phase.active || voice.listening }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 10) {
                Emblem()
                Text("OpenSkyDive").font(.system(size: 22, weight: .bold, design: .rounded))
                Spacer()
                Button { setup = true } label: {
                    Image(systemName: "gearshape").font(.title3).frame(width: 30, height: 30)
                }.buttonStyle(.plain).help("Setup · Providers and permissions").disabled(locked)
            }
            Picker("Mode", selection: Binding(get:{ session.live }, set:{
                session.switchWorkspace(live:$0, web:session.webMode)
            })) {
                Text("Demo").tag(false)
                Text("Live Mac").tag(true)
            }.pickerStyle(.segmented).labelsHidden().controlSize(.large).disabled(locked)
                .onChange(of: session.live) { _, live in
                    if live { refresh() }
                }
            if session.live {
                Picker("Workspace",selection:Binding(get:{ session.webMode }, set:{
                    session.switchWorkspace(live:true, web:$0)
                })) {
                    Text("Apps").tag(false)
                    Text("Web").tag(true)
                }.pickerStyle(.segmented).labelsHidden().disabled(locked)
                if session.provider.local {
                    Toggle("Extended · up to 100 actions",isOn:$session.extended)
                        .help("Local model only. Critical steps still require review.").disabled(locked)
                    if session.extended {
                        Picker("Time limit", selection:$session.extendedMinutes) {
                            Text("60 min").tag(60)
                            Text("75 min").tag(75)
                        }.pickerStyle(.segmented).disabled(locked)
                    }
                }
                if session.longRun, session.phase.active, let start = session.started {
                    HStack { Label("Elapsed",systemImage:"clock"); Text(start,style:.timer).monospacedDigit() }
                }
                ScrollView {
                    if session.webMode { WebControls(session:session,desk:session.browser,locked:locked) } else { desktop }
                }
            } else { practice }
            Divider()
            HStack(spacing: 10) {
                Image(systemName: session.live ? "network" : "lock.shield").font(.title2).foregroundStyle(Color.sea)
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.live ? session.provider.display : "Local planner").fontWeight(.semibold).lineLimit(1)
                    Text(session.live ? (session.provider.local ? "On this Mac" : session.provider.url?.host ?? "Check setup") : "Offline · No API key").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }.padding(.horizontal, 22).padding(.top, 28).padding(.bottom, 24)
            .frame(width: 310).frame(maxHeight: .infinity).background(Color.wash)
            .onAppear { if session.live { refresh() } }
    }

    var practice: some View {
        VStack(alignment: .leading, spacing: 14) {
            Caption("Practice workspace")
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Image(systemName: "note.text").foregroundStyle(Color.sea)
                    Text("Practice note").fontWeight(.medium)
                    Spacer()
                    Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(Color.sea)
                }.foregroundStyle(.secondary)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(session.note.title.isEmpty ? "Untitled" : session.note.title)
                            .font(.system(size: 21, weight: .semibold, design: .serif))
                            .foregroundStyle(session.note.title.isEmpty ? .secondary : .primary)
                        Text(session.note.body.isEmpty ? "Your note will appear here." : session.note.body)
                            .font(.system(size: 14)).lineSpacing(5).foregroundStyle(session.note.body.isEmpty ? .secondary : .primary)
                    }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
            }.padding(18).panel().shadow(color: .black.opacity(0.035), radius: 6, y: 3)
            Text("Only this note can change. Try “Title: body”, “Append …”, “Rename …” or “Clear note”. Quitting discards the note.")
                .foregroundStyle(.secondary).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        }
    }

    func refresh() {
        apps = Target.available()
        if let target = session.target, !apps.contains(target) { session.target = nil }
        if !session.destinations.allSatisfy(apps.contains) { session.destinations = [] }
        voice.refresh()
    }

    var desktop: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Caption(session.startingFromRequest ? "App · optional" : "Target app")
                Spacer()
                Button { refresh() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.plain).help("Refresh apps")
            }
            Picker("Target app", selection: $session.target) {
                Text(session.navigate ? "From approved list" : "From your request").tag(nil as Target?)
                ForEach(apps) { app in Text(app.name + " · " + String(app.id)).tag(Optional(app)) }
            }.labelsHidden().controlSize(.large)
            .onChange(of:session.target) { _,_ in session.destinations = [] }
            Toggle("AI app & window navigation",isOn:$session.navigate)
                .onChange(of:session.navigate) { _, enabled in
                    if enabled && session.appChoices.isEmpty { session.appChoices = AppChoice.suggested() }
                }
            if session.navigate {
                VStack(alignment:.leading,spacing:7) {
                    Caption("Apps AI can propose opening")
                    ScrollView {
                        ForEach(session.appChoices) { item in
                            HStack {
                                Text(item.name).lineLimit(1).help(item.url.path)
                                Spacer()
                                Button { session.appChoices.removeAll { $0.id == item.id } } label: {
                                    Image(systemName:"minus.circle")
                                }.buttonStyle(.plain).accessibilityLabel("Remove " + item.name)
                            }
                        }
                    }.frame(height:96)
                    Button("Add application…") { picking = true }.disabled(session.appChoices.count >= 20)
                    if !pickerIssue.isEmpty { Text(pickerIssue).foregroundStyle(.orange) }
                    if let active = session.activeTarget { Text("Active · " + active.name).bold() }
                }.fileImporter(isPresented:$picking,allowedContentTypes:[.applicationBundle]) { result in
                    guard case .success(let url) = result else { return }
                    guard let item = AppChoice(url), !session.appChoices.contains(where: { $0.id == item.id }) else {
                        pickerIssue = "Unavailable, protected or already listed."
                        return
                    }
                    pickerIssue = ""
                    session.appChoices.append(item)
                }
            } else if let first = session.target {
                VStack(alignment:.leading,spacing:8) {
                    HStack {
                        Caption("App sequence")
                        Spacer()
                        if !session.destinations.isEmpty {
                            Button("Undo last") { session.destinations.removeLast() }.buttonStyle(.link)
                        }
                    }
                    ForEach(Array(([first] + session.destinations).enumerated()),id:\.offset) { step,app in
                        HStack {
                            Image(systemName:session.stage == step ? "arrow.right.circle.fill" : "circle")
                                .foregroundStyle(Color.sea)
                            Text("\(step+1)  \(app.name) · \(app.id)").lineLimit(1)
                        }.fontWeight(session.stage == step ? .semibold : .regular)
                    }
                    if session.destinations.count < 3 {
                        Menu("Add next app…") {
                            ForEach(apps.filter { $0 != (session.destinations.last ?? first) && Policy.allowedApp($0.name) }) { app in
                                Button(app.name + " · " + String(app.id)) { session.destinations.append(app) }
                            }
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                Label(voice.accessibility ? "Accessibility allowed" : "Open apps and links",
                      systemImage: voice.accessibility ? "checkmark.circle.fill" : "hand.raised")
                    .fontWeight(.semibold).foregroundStyle(Color.sea)
                Text(!voice.accessibility ? "Leave the app on From your request to open an app or link. Reading or controlling windows needs Accessibility." :
                        session.navigate ? "Leave Target app empty to let AI choose. Review app names and window titles before sharing." :
                        session.startingFromRequest ? "Name the app in your request, or pick a running app above to work in its window." :
                        "Check each window before sharing. Use Add next app to carry a reviewed result forward.")
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                Button("Provider & permissions…") { setup = true }
            }.padding(16).panel()
            Text("Switches require approval. Other actions may run in the background.")
                .foregroundStyle(.secondary).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            Spacer()
        }.disabled(locked)
    }
}

private struct WebControls: View {
    @ObservedObject var session: Session
    @ObservedObject var desk: WebDesk
    let locked: Bool
    @State private var providers = ""
    @State private var frames = ""
    @State private var issue = ""
    @State private var privateStart = false
    private var editable:Bool { !locked || session.phase == .paused }

    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Caption("Private web workspace")
            Group {
                TextField("https://… or blank for sample",text:$session.address)
                DisclosureGroup("Trusted sites") {
                    VStack(alignment:.leading,spacing:8) {
                        Text("Exact HTTPS origins separated by spaces. Applies to the next window.")
                        TextField("Sign-in providers",text:$providers)
                        TextField("Embedded websites",text:$frames)
                        Toggle("Start with private sign-in",isOn:$privateStart)
                    }.padding(.top,6)
                }
                Button("Open web window",systemImage:"safari") {
                    do {
                        try desk.open(session.address.trimmingCharacters(in:.whitespacesAndNewlines),login:providers,frames:frames,privateStart:privateStart)
                        issue = ""
                    } catch { issue = error.localizedDescription }
                }.buttonStyle(Solid())
            }.disabled(locked).textFieldStyle(.roundedBorder)
            if !desk.currentSite.isEmpty {
                Text(desk.currentSite).font(.callout.monospaced()).textSelection(.enabled)
                if desk.manual {
                    Label("Private · AI paused",systemImage:"lock.fill").foregroundStyle(Color.sea)
                    Text("Sign in yourself. Verify the site in the title bar. Return here after the redirect.")
                    Button("Finish private sign-in") {
                        do { try desk.endSignIn(); issue = "" } catch { issue = error.localizedDescription }
                    }
                } else {
                    if !desk.surfaces.isEmpty || desk.selection != nil {
                        Picker("Observe",selection:Binding(get:{ desk.selection ?? "" },set:{
                            do { try desk.select($0.isEmpty ? nil : $0); issue = "" }
                            catch { issue = error.localizedDescription }
                        })) {
                            Text("Main page").tag("")
                            if let old = desk.selection, !desk.surfaces.contains(where:{ $0.id == old }) {
                                Text("Frame replaced · choose again").tag(old)
                            }
                            ForEach(desk.surfaces) { surface in Text(surface.origin).tag(surface.id) }
                        }.disabled(!editable)
                        Text("Inspect only one visible frame at a time. Pause before changing it.").font(.caption)
                    }
                    Button("Private sign-in") { session.signIn() }.disabled(!editable || desk.currentSite == "Offline sample")
                }
                Button("Close & forget website") { desk.clear(); issue = "" }.disabled(locked)
                if !desk.blocked.isEmpty { Text(desk.blocked).foregroundStyle(.orange) }
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
            Text("New windows start signed out. No shared browser login. Keep passwords and codes out of chat.")
            Divider()
            Label("Try it offline",systemImage:"rectangle.stack").bold()
            Text("Leave the address blank and open the sample. Inspect lists page controls, including items below the fold.")
            Button("Use sample request") {
                session.draft = "Expand Catalog, then expand Filters. Choose West in Region. Then press Show stock."
            }.disabled(locked)
        }.frame(maxWidth:.infinity,alignment:.leading).fixedSize(horizontal:false,vertical:true)
    }
}
