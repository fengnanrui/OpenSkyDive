import SwiftUI

struct Decision: View {
    @ObservedObject var session: Session
    let review: Review
    @State private var confirmed = false
    @State private var locating = false
    @State private var locationIssue = false
    @State private var editing = false
    @State private var editingEnd = false
    @State private var armed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(review.risk == .consequential ? "Confirm consequential action" : "Approve one action?", systemImage: "hand.raised.fill").font(.headline)
                    .foregroundStyle(review.risk == .consequential ? Color.orange : Color.sea)
                Spacer()
                if session.live && session.webMode && review.item.reveal != true {
                    Button("Show on page",systemImage:"scope") {
                        locating = true
                        locationIssue = false
                        Task { @MainActor in
                            defer { locating = false }
                            do {
                                let rect = try await session.browser.outline(review)
                                guard session.review?.id == review.id else { return }
                                session.browser.view?.window?.orderFront(nil)
                                Highlight.shared.show(rect)
                            } catch { locationIssue = true }
                        }
                    }.disabled(locating)
                    .help("Check and outline the target for two seconds without clicking")
                }
                if let frame = review.item.frame {
                    Button("Highlight",systemImage:"scope") { Highlight.shared.show(frame) }
                        .help("Outline the last observed position for two seconds")
                }
            }
            if locationIssue { Text("Couldn’t locate the current control. Inspect the page again.").foregroundStyle(.orange) }
            if let pair = session.dropPair, let a = pair.source.image, let b = pair.destination.image, let points = review.proposal.points {
                HStack {
                    ForEach([false,true],id:\.self) { end in
                        Button { editingEnd = end; editing = true } label: {
                            VStack {
                                PointerMap(image:end ? b : a,points:end ? Array(points.suffix(2)) : Array(points.prefix(2)))
                                    .frame(width:200,height:96)
                                Text(end ? "Adjust drop point" : "Adjust start")
                            }
                        }.buttonStyle(.plain)
                    }
                    Text("Real mouse. Stop releases at the last position.").font(.callout)
                }.sheet(isPresented:$editing) {
                    PointerEditor(image:editingEnd ? b : a,points:editingEnd ? Array(points.suffix(2)) : Array(points.prefix(2))) { newPoint in
                        let path = editingEnd ? Array(points.prefix(2))+newPoint : newPoint+Array(points.suffix(2))
                        let ok = session.adjustPointer(review.id,points:path)
                        if ok { editing = false }
                        return ok
                    }
                }
            } else if let frame = session.reviewFrame, let image = frame.image, let points = review.proposal.points {
                HStack {
                    PointerMap(image:image,points:points).frame(width:220,height:116)
                    VStack(alignment:.leading) {
                        Text("This moves the real pointer. Keep the mouse still.")
                        Button("Inspect or adjust…") { editing = true }
                    }
                }
                .sheet(isPresented:$editing) {
                    PointerEditor(image:image,points:points) { newPoints in
                        let updated = session.adjustPointer(review.id,points:newPoints)
                        if updated { editing = false }
                        return updated
                    }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    Text(review.scene.app + "  /  " + review.scene.window).foregroundStyle(.secondary)
                    Text(review.label).font(.title3.bold())
                    Text("Control · " + review.item.role)
                    if let path = session.launchPath { Text(path).font(.caption.monospaced()) }
                    if review.item.replace || !review.item.value.isEmpty {
                        value(review.proposal.operation == .handoff ? "Destination process" : (review.proposal.operation.pointer ? "Path in thousandths" : "Current value"), review.item.value)
                    }
                    if let replacement = review.proposal.finalValue(for:review.item) { value(review.proposal.operation == .handoff ? "Carry to next app · no typing yet" : "New value", replacement) }
                    if let list = review.item.options { Text("Options · " + list.joined(separator:", ")) }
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
    @State private var continuous = false
    @State private var pointer = false
    @State private var zoom = false
    @State private var originalSize = false

    @ViewBuilder var vision: some View {
        if let pair = session.dropPair, let a = pair.source.image, let b = pair.destination.image {
            HStack {
                Image(decorative:a,scale:1).resizable().scaledToFit().frame(width:132,height:82)
                Image(systemName:"arrow.right")
                Image(decorative:b,scale:1).resizable().scaledToFit().frame(width:132,height:82)
                Button("Remove") { session.readWindow(id) }
            }
            Toggle("Use both images locally to plan a drag to " + pair.window.name,isOn:$includePixels).disabled(!armed || !omitted.isEmpty)
            if !omitted.isEmpty { Text("Restore excluded controls or remove both images.").foregroundStyle(.orange) }
        } else if let frame = session.pixels, let image = frame.image {
            HStack {
                Button { zoom = true } label: {
                    Image(decorative:image,scale:1).resizable().scaledToFit().frame(width:106,height:72)
                }.buttonStyle(.plain).help("Inspect full image")
                VStack(alignment:.leading,spacing:5) {
                    Button("Enlarge") { zoom = true }
                    if !session.usingEdge {Button("Remove") { session.readWindow(id) }}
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
            if !session.usingEdge && frame.scope == .window && session.nextTarget == nil {
                Toggle("Plan a mouse click, drag or scroll from this image",isOn:$pointer).disabled(!armed)
            }
            if !omitted.isEmpty { Text("Remove the image before excluding controls.").foregroundStyle(.orange) }
        } else if session.activeTarget != nil {
            HStack {
                if session.readingImage { ProgressView().controlSize(.small); Text("Capturing…") }
                else if session.visualText != nil { Button("Remove OCR") { session.readWindow(id) } }
                else {
                    Button("Read text") { session.readWindow(id) }
                    Button("Window image",systemImage:"photo") { session.readWindow(id,scope:.window) }
                    if session.provider.local {
                        if session.dropWindows.isEmpty {
                            Button("Drag across…") { session.inspectDrop(id) }
                        } else {
                            Menu("Drop in…") {
                                ForEach(session.dropWindows) { w in Button(w.name) { session.inspectDrop(id,to:w) } }
                            }
                        }
                        Button("Full display",systemImage:"display") { session.readWindow(id,scope:.display) }
                            .help("Preview all visible apps on the target display except OpenSkyDive. Local model only.")
                    }
                }
            }.disabled(!armed)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(session.provider.local ? "Use this observation on device?" : session.usingEdge ? "Share \(session.pixels == nil ? "text" : "chart image") from \(scene.window)?" : continuous ? "Share public pages for this task?" : "Share this observation once?", systemImage: "network").font(.headline)
            if session.usingEdge && session.pixels != nil {
                Text("Allow for task includes updated pictures of this chart and requested hovering. Clicks and drags require approval.")
                    .fixedSize(horizontal:false,vertical:true)
            } else if session.usingEdge && omitted.isEmpty {
                Text(session.provider.local ? "Allow for task lets the local model browse this tab on this site." :
                       "Allow for task shares updated text from this Edge tab on this site, including signed-in content, and permits low-risk browsing until the task ends.")
                    .fixedSize(horizontal:false,vertical:true)
            } else if session.researching && omitted.isEmpty {
                Toggle(session.provider.local ? "Continue locally on this public site." :
                       "Share updated text and links on this site with this model for this task. Follow eligible links automatically.",isOn:$continuous)
                    .fixedSize(horizontal:false,vertical:true).disabled(!armed)
            } else if session.canContinueLocally && omitted.isEmpty {
                Toggle("Continue locally · read updated controls here, auto-scroll, focus or expand. Review writes and clicks.",isOn:$continuous)
                    .fixedSize(horizontal:false,vertical:true).disabled(!armed)
            }
            if continuous {
                Picker("Auto pace",selection:$session.pace) {
                    ForEach(ActionPace.allCases,id:\.self) { pace in Text(pace.rawValue).tag(pace) }
                }.pickerStyle(.segmented)
                 .help("Changes the delay before low-risk actions. Approvals stay manual.")
            } else { vision }
            if let error = session.visionError { Text(error).foregroundStyle(.orange) }
            Text(session.provider.destination).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            Text("Uncheck controls to exclude them. The planner also receives your request, plan, prior action summaries and any OCR text shown.").fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text(session.taskText).foregroundStyle(.secondary)
                    if let next = session.nextTarget { Text("Next app · " + next.name).bold() }
                    if let data = session.carriedText { Text("Approved data · " + data).bold() }
                    if let text = session.visualText { Text("OCR · " + text).foregroundStyle(Color.sea) }
                    Text(scene.app + " / " + scene.window + (scene.truncated ? " · Partial view" : "")).bold()
                    ForEach(scene.controls) { item in
                        Toggle(isOn:Binding(get:{ !omitted.contains(item.id) },set:{ included in
                            if included { omitted.remove(item.id) } else { continuous = false; omitted.insert(item.id) }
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
                if session.dropPair != nil {
                    Button("Plan drag locally") { session.planDrop(id) }.buttonStyle(Solid()).disabled(!armed || !includePixels || !omitted.isEmpty)
                } else if session.usingEdge {
                    Button(session.provider.local ? "Plan once" : "Share once") {
                        session.share(id,excluding:omitted,includePixels:session.pixels != nil && includePixels,
                                      pointer:session.pixels != nil && !session.provider.local)
                    }.disabled(!armed || (session.pixels != nil && (!includePixels || !omitted.isEmpty)))
                    if omitted.isEmpty {
                        Button("Allow for task") {
                            session.share(id,includePixels:session.pixels != nil && includePixels,
                                          pointer:session.pixels != nil && !session.provider.local,continuous:true)
                        }.buttonStyle(Solid()).disabled(!armed || (session.pixels != nil && !includePixels))
                    }
                } else {
                Button(session.provider.local ? "Plan locally" : "Share & plan") { session.share(id, excluding: omitted, includePixels:session.pixels != nil && includePixels, pointer:session.pixels != nil && pointer, continuous:continuous) }.buttonStyle(Solid()).disabled(!armed || session.readingImage || (session.pixels != nil && (!includePixels || !omitted.isEmpty)))
                }
                Spacer()
            }
        }.padding(18).panel(Color.wash)
        .task(id: id) {
            do { try await Task.sleep(for: .seconds(max(0.45, NSEvent.doubleClickInterval))) } catch { return }
            armed = true
        }
    }
}

private struct PointerMap: View {
    let image: CGImage
    let points: [Int]
    var body: some View {
        Image(decorative:image,scale:1).resizable().scaledToFit()
            .overlay {
                GeometryReader { geo in
                    let positions = stride(from:0,to:points.count,by:2).map { i in
                        CGPoint(x:geo.size.width*CGFloat(points[i])/1000,y:geo.size.height*CGFloat(points[i+1])/1000)
                    }
                    if positions.count == 2 {
                        Path { path in path.addLines(positions) }.stroke(Color.orange,style:StrokeStyle(lineWidth:3,dash:[6,4]))
                    }
                    ForEach(positions.indices,id:\.self) { i in
                        Circle().strokeBorder(i == 0 ? Color.orange : Color.green,lineWidth:3)
                            .background(Circle().stroke(Color.black,lineWidth:1))
                            .frame(width:19,height:19).position(positions[i])
                    }
                }
            }
    }
}

private struct PointerEditor: View {
    let image: CGImage
    @State var points: [Int]
    var save: ([Int]) -> Bool
    @State private var invalid = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack {
            Text(points.count == 4 ? "Drag from the orange start to the green destination to redraw." : "Click the desired point to adjust.")
            PointerMap(image:image,points:points)
                .overlay {
                    GeometryReader { geo in
                        Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onEnded { value in
                            func pair(_ p:CGPoint) -> [Int] {
                                [Int((1000*p.x/geo.size.width).rounded()),Int((1000*p.y/geo.size.height).rounded())]
                            }
                            let raw = points.count == 4 ? pair(value.startLocation) + pair(value.location) : pair(value.location)
                            if raw.allSatisfy({ (0...1000).contains($0) }) { points = raw }
                        })
                    }
                }
            HStack {
                Text(points.description).monospacedDigit()
                Spacer()
                Button("Cancel") { dismiss() }
                if invalid { Text("Choose a new path within the window content.").foregroundStyle(.orange) }
                Button("Review path") { invalid = !save(points) }
            }
        }.padding(20).frame(width:800,height:540)
    }
}
