import AVFoundation
import Speech
import SwiftUI

struct VoiceOptions: View {
    @Binding var locale:Locale
    @Binding var inputOnly:Bool

    var body:some View {
        Picker("Voice language",selection:$locale) {
            Text("System").tag(Locale.current)
            ForEach(["zh_CN","en_US"].filter{ Locale(identifier:$0) != Locale.current },id:\.self) { code in
                Text(Locale.current.localizedString(forIdentifier:code) ?? code).tag(Locale(identifier:code))
            }
        }
        if #available(macOS 26,*) {
            Toggle("Mic only · no spoken replies",isOn:$inputOnly)
                .help("Use direct microphone input when voice processing fails.")
        }
    }
}

@MainActor
final class Voice: ObservableObject {
    @Published var listening = false
    @Published var finishing = false
    @Published var locale = Locale.current
    @Published var inputOnly=false
    private var fileTask: Task<Void,Never>?
    @Published var transcript = ""
    @Published var issue = ""
    @Published var mic = false
    @Published var speech = false
    @Published var accessibility = false
    private lazy var engine = AVAudioEngine()
    private var activeRecognizer: SFSpeechRecognizer?
    private var recognition: SFSpeechRecognitionTask?
    private var input: SFSpeechAudioBufferRecognitionRequest?
    private var timeout: Task<Void, Never>?
    private var generation = UUID()
    private var tapped = false

    func refresh() {
        mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        speech = SFSpeechRecognizer.authorizationStatus() == .authorized
        accessibility = Access.granted
    }

    func requestMic() {
        AVCaptureDevice.requestAccess(for: .audio) { _ in Task { @MainActor in self.refresh() } }
    }

    func requestSpeech() {
        SFSpeechRecognizer.requestAuthorization { _ in Task { @MainActor in self.refresh() } }
    }

    func start(duplex: Bool = false, onFinal: ((String) -> Void)? = nil) {
        guard !listening, mic, speech else { return }
        issue = ""
        transcript = ""
        let supported = SFSpeechRecognizer.supportedLocales().sorted { $0.identifier < $1.identifier }
        guard let language=Dictation.matching(locale,in:supported),
              let recognizer = SFSpeechRecognizer(locale:language), recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            issue = "Local speech recognition isn’t available for this Mac or language. Type your request."
            return
        }
        activeRecognizer = recognizer
        if duplex {
            // Request system voice processing only for explicitly started talk sessions.
            engine = AVAudioEngine()
            do { try engine.inputNode.setVoiceProcessingEnabled(true) }
            catch { issue = "Voice processing unavailable. Try Dictate with headphones."; return }
        }
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            issue = "No microphone input is available."
            return
        }
        let buffer = SFSpeechAudioBufferRecognitionRequest()
        buffer.requiresOnDeviceRecognition = true
        buffer.shouldReportPartialResults = true
        input = buffer
        let token = generation
        recognition = recognizer.recognitionTask(with: buffer) { result, error in
            let words = result?.bestTranscription.formattedString
            let final = result?.isFinal == true && error == nil
            Task { @MainActor in
                guard token == self.generation else { return }
                if let words { self.transcript = words }
                if error != nil || final {
                    if self.transcript.isEmpty { self.issue = "No speech recognized. Try again or type your request." }
                    self.stop()
                    if final, let words, !words.isEmpty { onFinal?(words) }
                }
            }
        }
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { audio, _ in buffer.append(audio) }
        tapped = true
        do {
            try engine.start()
            listening = true
            timeout = Task {
                try? await Task.sleep(nanoseconds: 45_000_000_000)
                if !Task.isCancelled { end() }
            }
        } catch {
            issue = "Couldn’t start the microphone."
            stop()
        }
    }

    func load(_ file: URL) {
        guard !listening else { return }
        let token = generation
        issue = ""
        transcript = ""
        listening = true
        finishing = true
        fileTask = Task {
            do {
                let text = try await Dictation.transcribe(file,locale:locale)
                guard token == generation else { return }
                transcript = text
            } catch {
                guard token == generation else { return }
                issue = (error as? Problem)?.message ?? "Could not transcribe this local file."
            }
            stop()
        }
    }

    func end() {
        guard listening, !finishing else { stop(); return }
        finishing = true
        if tapped {
            engine.stop()
            engine.inputNode.removeTap(onBus:0)
            tapped = false
        }
        input?.endAudio()
        input = nil
        timeout?.cancel()
        timeout = Task {
            do { try await Task.sleep(for:.seconds(2)) } catch { return }
            issue = "Using the latest partial transcript. Check the final words."
            stop()
        }
    }

    func stop() {
        generation = UUID()
        finishing = false
        fileTask?.cancel()
        fileTask = nil
        timeout?.cancel()
        timeout = nil
        if tapped { engine.stop() }
        if tapped { engine.inputNode.removeTap(onBus: 0); tapped = false }
        input?.endAudio()
        input = nil
        recognition?.cancel()
        recognition = nil
        activeRecognizer = nil
        listening = false
    }
}
