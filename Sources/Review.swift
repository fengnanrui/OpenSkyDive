import SwiftUI

struct Decision: View {
    @ObservedObject var session: Session
    let review: Review
    @State private var confirmed = false
    @State private var armed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(review.risk == .consequential ? "Confirm consequential action" : "Approve one action?", systemImage: "hand.raised.fill").font(.headline)
                    .foregroundStyle(review.risk == .consequential ? Color.orange : Color.sea)
                Spacer()
                if let frame = review.item.frame {
                    Button("Highlight",systemImage:"scope") { Highlight.shared.show(frame) }
                        .help("Outline the last observed position for two seconds")
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    Text(review.scene.app + "  /  " + review.scene.window).foregroundStyle(.secondary)
                    Text(review.label).font(.title3.bold())
                    Text("Control · " + review.item.role)
                    if review.item.replace || !review.item.value.isEmpty {
                        value(review.proposal.operation == .handoff ? "Destination process" : "Current value", review.item.value)
                    }
                    if let replacement = review.proposal.finalValue(for:review.item) { value(review.proposal.operation == .handoff ? "Carry to next app · no typing yet" : "New value", replacement) }
                    if let path = review.item.path {
                        Text(path).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    if let rect = review.item.frame { Text("Position \(rect.minX.formatted()), \(rect.minY.formatted())").font(.caption) }
                    if let expected = review.proposal.expect { Text("Expected · " + expected) }
                    Text("Planner · " + review.proposal.summary).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }.frame(maxHeight: 188)
            if review.risk == .consequential {
                Toggle(review.proposal.operation == .handoff ? "I approve this text and switching to the next app." : "I checked this change and accept its consequences.", isOn: $confirmed)
                    .disabled(!armed)
            } else if session.live {
                Text("Check the target carefully. This may submit data, overwrite text or trigger an irreversible change.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Decline & stop") { session.stop(rejected: true) }
                Spacer()
                Button(review.proposal.operation == .replace ? "Approve replacement" : "Approve " + review.proposal.operation.title.lowercased()) {
                    session.approve(review.id, confirmed: confirmed)
                }.buttonStyle(Solid()).disabled(!armed || (review.risk == .consequential && !confirmed))
            }
        }.padding(18).panel(Color.wash)
        .onDisappear { Highlight.shared.clear() }
        .task(id: review.id) {
            do { try await Task.sleep(for: .seconds(max(0.45, NSEvent.doubleClickInterval))) } catch { return }
            armed = true
        }
    }

    private func value(_ title: String, _ content: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Caption(title)
            Text(content.isEmpty ? "(empty)" : String(reflecting: content))
                .font(.system(.body, design: .monospaced)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SharePreview: View {
    @ObservedObject var session: Session
    let scene: SceneState
    let id: UUID
    @Binding var omitted: Set<Int>
    @State private var armed = false
    @State private var includePixels = false
    @State private var zoom = false
    @State private var originalSize = false

    @ViewBuilder var vision: some View {
        if let frame = session.pixels, let image = frame.image {
            HStack {
                Button { zoom = true } label: {
                    Image(decorative:image,scale:1).resizable().scaledToFit().frame(width:106,height:72)
                }.buttonStyle(.plain).help("Inspect full image")
                VStack(alignment:.leading,spacing:5) {
                    Button("Enlarge") { zoom = true }
                    Button("Remove") { session.readWindow(id) }
                }
                Toggle(session.provider.local
                       ? "Use every visible pixel in this image locally. No redaction."
                       : "Send this unredacted window image to the endpoint below.",isOn:$includePixels)
                    .disabled(!armed || !omitted.isEmpty)
                    .fixedSize(horizontal:false,vertical:true)
            }
            .sheet(isPresented:$zoom) {
                VStack {
                    if originalSize {
                        ScrollView([.horizontal,.vertical]) {
                            Image(decorative:image,scale:1).fixedSize()
                        }
                    } else {
                        Image(decorative:image,scale:1).resizable().scaledToFit()
                    }
                    HStack {
                        Button(originalSize ? "Fit image" : "Full size") { originalSize.toggle() }
                        Button("Done") { zoom = false }.keyboardShortcut(.cancelAction)
                    }
                }.padding().frame(width:780,height:500)
            }
            if !omitted.isEmpty { Text("Remove the image before excluding controls.").foregroundStyle(.orange) }
        } else {
            HStack {
                if session.readingImage { ProgressView().controlSize(.small); Text("Capturing…") }
                else if session.visualText != nil { Button("Remove OCR") { session.readWindow(id) } }
                else {
                    Button("Read text") { session.readWindow(id) }
                    Button("Window image",systemImage:"photo") { session.readWindow(id,scope:.window) }
                    if session.provider.local {
                        Button("Full display",systemImage:"display") { session.readWindow(id,scope:.display) }
                            .help("Preview all visible apps on the target display except Tandem. Local model only.")
                    }
                }
            }.disabled(!armed)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(session.provider.local ? "Use this observation on device?" : "Share this observation once?", systemImage: "network").font(.headline)
            vision
            if let error = session.visionError { Text(error).foregroundStyle(.orange) }
            Text(session.provider.destination).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            Text("Uncheck controls to exclude them. The planner also receives your request, plan, prior action summaries and any OCR text shown.").fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if let next = session.nextTarget { Text("Next app · " + next.name).bold() }
                    if let data = session.carriedText { Text("Approved data · " + data).bold() }
                    if let text = session.visualText { Text("OCR · " + text).foregroundStyle(Color.sea) }
                    Text(scene.app + " / " + scene.window + (scene.truncated ? " · Partial view" : "")).bold()
                    ForEach(scene.controls) { item in
                        Toggle(isOn:Binding(get:{ !omitted.contains(item.id) },set:{ included in
                            if included { omitted.remove(item.id) } else { omitted.insert(item.id) }
                        })) {
                            VStack(alignment:.leading) {
                                if let path = item.path { Text(path).font(.caption.monospaced()).foregroundStyle(.secondary) }
                                let actions = item.actions.map(\.rawValue).joined(separator:", ")
                                let range = item.limits.map { " range \($0)" } ?? ""
                                Text("#\(item.id) \(item.role)  \(item.label)  \(item.value)\(range) \(actions.isEmpty ? "" : "[\(actions)]")\(item.focused == true ? " [focused]" : "")")
                            }.opacity(omitted.contains(item.id) ? 0.55 : 1)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled).padding(12)
            }.frame(maxHeight: 180).panel()
            HStack {
                Button("Decline & stop") { session.stop(rejected: true) }
                Button(session.provider.local ? "Plan locally" : "Share & plan") { session.share(id, excluding: omitted, includePixels:includePixels) }.buttonStyle(Solid()).disabled(!armed || session.readingImage || (session.pixels != nil && (!includePixels || !omitted.isEmpty)))
                Spacer()
            }
        }.padding(18).panel(Color.wash)
        .task(id: id) {
            do { try await Task.sleep(for: .seconds(max(0.45, NSEvent.doubleClickInterval))) } catch { return }
            armed = true
        }
    }
}
