import SwiftUI

struct Setup: View {
    @ObservedObject var session: Session
    @ObservedObject var voice: Voice
    @State private var config: Provider
    @State private var screenAllowed = false
    @State private var importError = false
    @Environment(\.dismiss) private var dismiss
    private let closeWindow: (() -> Void)?

    init(session: Session, voice: Voice, closeWindow: (() -> Void)? = nil) {
        self.session = session
        self.voice = voice
        self.closeWindow = closeWindow
        _config = State(initialValue: session.provider)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Setup").font(.title.bold())
            Picker("Planner", selection:Binding(get:{ config.local ? 0 : config.responses ? 1 : 2 },set:{ choice in
                config = choice == 1 ? Provider(endpoint:Provider.responsesEndpoint,model:Provider.responsesModel) :
                    Provider(local:choice == 0)
            })) {
                Text("On this Mac · Apple Intelligence").tag(0)
                Text("OpenAI Responses").tag(1)
                Text("Chat Completions").tag(2)
            }
            if config.local {
                Text(LocalModel.available ? "Ready. Model input stays on this Mac." : "Requires macOS 26 and an available Apple Intelligence model.")
            } else {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    Text("Endpoint")
                    TextField("Full endpoint URL", text:Binding(get:{ config.endpoint },set:{ endpoint in
                        guard config.endpoint != endpoint else { return }
                        config.key = ""
                        config.allowPublicWeb = false
                        config.endpoint = endpoint
                    }))
                }
                GridRow {
                    Text("Model")
                    TextField("Model name", text: $config.model).onChange(of:config.model) { _,_ in config.allowPublicWeb = false }
                }
                GridRow {
                    Text("API key")
                    HStack {
                        SecureField("Optional for local models", text: $config.key)
                        if config.endpoint == Provider.responsesEndpoint {
                            Button("Load .env…") {
                                let picker = NSOpenPanel()
                                picker.showsHiddenFiles = true
                                picker.allowsMultipleSelection = false
                                picker.canChooseDirectories = false
                                picker.message = "Choose a file containing OPENAI_API_KEY and OPENAI_MODEL. Used in memory for this session only."
                                guard picker.runModal() == .OK, let file = picker.url else { return }
                                do { config = try Provider.openAIConfiguration(from:file) }
                                catch { config.key = ""; importError = true }
                            }
                            .alert("Could not load the model and key.",isPresented:$importError) {
                                Button("OK",role:.cancel) {}
                            } message:{ Text("Check the OPENAI_MODEL and OPENAI_API_KEY entries.") }
                        }
                    }
                }
            }.textFieldStyle(.roundedBorder)
            Toggle("For new public web tasks, automatically send requests, page text and links to this model until quit.",isOn:$config.allowPublicWeb)
                .fixedSize(horizontal:false,vertical:true)
            Text("Use HTTPS or loopback HTTP. No query strings. Changing the URL clears the key. Settings and key are kept in memory until quit.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            ScrollView {
            VStack(alignment:.leading,spacing:14) {
            HStack {
                Caption("macOS permissions")
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise") { refresh() }.buttonStyle(.link)
            }
            permission("Accessibility", "Read and operate a selected window in Live Mac.", voice.accessibility) { Access.request() }
            if !voice.accessibility {
                if #available(macOS 27, *) {
                    Button("Open System & App Protection Override…") { openPrivacy("Accessibility") }.buttonStyle(.link)
                } else {
                    Button("Open Accessibility settings…") { openPrivacy("Accessibility") }.buttonStyle(.link)
                }
            }
            permission("Microphone", "Audio only during Dictate or Talk. Talk also reads aloud.", voice.mic) { voice.requestMic() }
            permission("Speech Recognition", "Transcribe locally with a supported system language.", voice.speech) { voice.requestSpeech() }
            permission("Screen Recording (optional)", "For OCR, window images and optional on-device display analysis.", screenAllowed) {
                _ = CGRequestScreenCaptureAccess()
                refresh()
            }
            if !screenAllowed {
                Button("Open Screen Recording settings…") { openPrivacy("ScreenCapture") }.buttonStyle(.link)
                Text("If already enabled, quit and reopen Tandem. After a signing change, remove the old entry and add the copy in Applications.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Text("Typed demos need no permissions. Review access in System Settings → Privacy & Security. Images are optional and reviewed before use.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            }.frame(height:config.local ? 410 : 295)
            HStack {
                Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
                Spacer()
                if (try? config.validate()) == nil { Text("Check URL, model and key.").foregroundStyle(.orange) }
                Button("Save for session") { session.provider = config; close() }
                    .buttonStyle(Solid()).disabled((try? config.validate()) == nil)
            }
        }.padding(26).frame(width: 565).tint(.sea)
            .onAppear { refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func refresh() {
        voice.refresh()
        screenAllowed = CGPreflightScreenCaptureAccess()
    }

    private func openPrivacy(_ pane: String) {
        if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_" + pane) {
            NSWorkspace.shared.open(url)
        }
    }

    private func close() {
        if let closeWindow { closeWindow() } else { dismiss() }
    }

    private func permission(_ title: String, _ detail: String, _ granted: Bool, request: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.semibold)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if granted { Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(Color.sea) }
            else { Button("Request", action: request).accessibilityLabel("Request " + title) }
        }
    }
}
