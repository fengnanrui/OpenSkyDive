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
                Text("Tandem").font(.system(size: 22, weight: .bold, design: .rounded))
                Spacer()
                Button { setup = true } label: {
                    Image(systemName: "gearshape").font(.title3).frame(width: 30, height: 30)
                }.buttonStyle(.plain).help("Setup · Providers and permissions").disabled(locked)
            }
            Picker("Mode", selection: $session.live) {
                Text("Demo").tag(false)
                Text("Live Mac").tag(true)
            }.pickerStyle(.segmented).labelsHidden().controlSize(.large).disabled(locked)
                .onChange(of: session.live) { _, live in
                    session.clearLog()
                    if live { refresh() }
                }
            if session.live {
                Picker("Workspace",selection:$session.webMode) {
                    Text("Apps").tag(false)
                    Text("Web").tag(true)
                }.pickerStyle(.segmented).labelsHidden().disabled(locked)
                    .onChange(of:session.webMode) { _,_ in session.clearLog() }
                ScrollView {
                    if session.webMode { web } else { desktop }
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

    var web: some View {
        VStack(alignment:.leading,spacing:14) {
            Caption("Private web workspace")
            TextField("https://… or blank for sample",text:$session.address)
                .textFieldStyle(.roundedBorder)
            Button("Open web window",systemImage:"safari") {
                do { try session.browser.open(session.address.trimmingCharacters(in:.whitespacesAndNewlines)); pickerIssue = "" }
                catch { pickerIssue = error.localizedDescription }
            }.buttonStyle(Solid())
            if !pickerIssue.isEmpty { Text(pickerIssue).foregroundStyle(.orange) }
            Text("Separate WebKit window. No shared browser login. Only the same website can open in this window. Don’t enter private data.")
            Divider()
            Label("Try it offline",systemImage:"rectangle.stack").bold()
            Text("Leave the address blank and open the sample. Inspect lists page controls, including items below the fold.")
            Button("Use sample request") {
                session.draft = "Expand Catalog, then expand Filters. Choose West in Region. Then press Show stock."
            }
        }.frame(maxWidth:.infinity,alignment:.leading).fixedSize(horizontal:false,vertical:true).disabled(locked)
    }

    var desktop: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Caption("Target app")
                Spacer()
                Button { refresh() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.plain).help("Refresh apps")
            }
            Picker("Target app", selection: $session.target) {
                Text("Select an app…").tag(nil as Target?)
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
                Label(voice.accessibility ? "Accessibility allowed" : "Accessibility needed",
                      systemImage: voice.accessibility ? "checkmark.circle.fill" : "hand.raised")
                    .fontWeight(.semibold).foregroundStyle(Color.sea)
                Text(session.navigate ? "Leave Target app empty to let AI choose. Review app names and window titles before sharing." : "Check each window before sharing. Use Add next app to carry a reviewed result forward.")
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                Button("Provider & permissions…") { setup = true }
            }.padding(16).panel()
            Text("Switches require approval. Other actions may run in the background.")
                .foregroundStyle(.secondary).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            Spacer()
        }.disabled(locked)
    }
}
