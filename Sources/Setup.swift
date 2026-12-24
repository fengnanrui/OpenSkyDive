import SwiftUI

struct Setup: View {
    @ObservedObject var session: Session
    @ObservedObject var voice: Voice
    @State private var config: Provider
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
            Picker("Planner", selection:$config.local) {
                Text("Chat Completions").tag(false)
                Text("On this Mac · Apple Intelligence").tag(true)
            }.onChange(of:config.local) { _,_ in config.key = "" }
            if config.local {
                Text(LocalModel.available ? "Ready. Model input stays on this Mac." : "Requires macOS 26 and an available Apple Intelligence model.")
            } else {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    Text("Endpoint")
                    TextField("Full endpoint URL", text: $config.endpoint).onChange(of: config.endpoint) { _, _ in config.key = "" }
                }
                GridRow {
                    Text("Model")
                    TextField("Model name", text: $config.model)
                }
                GridRow {
                    Text("API key")
                    SecureField("Optional for local models", text: $config.key)
                }
            }.textFieldStyle(.roundedBorder)
            Text("Use HTTPS or loopback HTTP. No query strings. Changing the URL clears the key. Settings and key are kept in memory until quit.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Caption("macOS permissions")
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise") { voice.refresh() }.buttonStyle(.link)
            }
            permission("Accessibility", "Read and operate a selected window in Live Mac.", voice.accessibility) { Access.request() }
            permission("Microphone", "Audio only during Dictate or Talk. Talk also reads aloud.", voice.mic) { voice.requestMic() }
            permission("Speech Recognition", "Transcribe locally with a supported system language.", voice.speech) { voice.requestSpeech() }
            permission("Screen Recording (optional)", "For OCR, window images and optional on-device display analysis.", CGPreflightScreenCaptureAccess()) { _ = CGRequestScreenCaptureAccess() }
            Text("Typed demos need no permissions. If a request was denied, review Tandem in System Settings → Privacy & Security, then refresh. Images are optional and reviewed before use.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
                Spacer()
                if (try? config.validate()) == nil { Text("Check URL, model and key.").foregroundStyle(.orange) }
                Button("Save for session") { session.provider = config; close() }
                    .buttonStyle(Solid()).disabled((try? config.validate()) == nil)
            }
        }.padding(26).frame(width: 565).tint(.sea)
            .onAppear { voice.refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in voice.refresh() }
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
