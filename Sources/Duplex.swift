import AVFoundation
import Speech

/// Detect the end of speech from audio duration, independent of how often
/// the recognizer emits punctuation, partial words or final segments.
struct TurnBoundary {
    private var talking = 0.0
    private var quiet = 0.0
    private var steady = 0.0
    private var peak = -100.0
    private var mean = -100.0
    private var noise = -64.0

    mutating func ended(power:Double, seconds:Double) -> Bool {
        let level = 10 * log10(max(power,1e-10))
        let floor = max(-44,noise+10)
        if talking == 0 && level < floor {
            noise += 0.06 * (max(-70,level)-noise)
            return false
        }
        if level >= floor {
            talking += seconds
            quiet = 0
        } else { quiet += seconds }
        peak = max(level,peak)
        if level < peak-12 && abs(level-mean) < 4 { steady += seconds }
        else { steady = 0 }
        mean = 0.7 * mean + 0.3 * level
        guard quiet >= 0.68 || steady >= 0.95 else { return false }
        let speech = talking >= 0.07
        self = TurnBoundary()
        return speech
    }
}

/// Reduce playback on sustained near-end energy before transcription returns.
/// A cough can lower the volume but cannot approve, dispatch or cancel a task.
struct SpeechDucking {
    private var onset=0.0
    private var release=0.0
    private var floor = -65.0
    private(set) var active=false
    mutating func process(power:Double,seconds:Double)->Bool {
        let level=10*log10(max(1e-10,power))
        if level>max(-42,floor+12) {
            onset += seconds
            release=0
            if onset>=0.075 { active=true }
        } else {
            onset=0
            release += seconds
            if release>=0.32 { active=false }
            if !active { floor += 0.04*(max(-72,level)-floor) }
        }
        return active
    }
}

/// One graph for far-end speech and processed near-end capture. The offline input
/// is used only by the synthetic acceptance test, never by the app UI.
@MainActor final class Duplex {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var synthesis = AVSpeechSynthesizer()
    private var speakerConverter: AVAudioConverter?
    private let playback = AVAudioFormat(standardFormatWithSampleRate:24000,channels:1)!
    private var rendering: Task<Void,Never>?
    private var results: Task<Void,Never>?
    private var pump: Task<Void,Never>?
    private var finishInput: (() -> Void)?
    private var input: AsyncStream<AVAudioPCMBuffer>.Continuation?
    private var outputID = UUID()
    private var running = false
    private var stopped = false
    private var tapped = false
    private(set) var outputFrames = 0
    private(set) var interrupted = 0
    private(set) var duckCount = 0
    private(set) var ducked = false
    var onVoice: (Bool)->Void = {_ in}
    private(set) var speaking = false
    private var queued = 0
    private var synthesized = false
    var onWords: (String,Bool) -> Void = { _,_ in }
    var onTurnEnd: () -> Void = {}
    var onFault: (String) -> Void = { _ in }

    @available(macOS 26,*)
    func start(locale:Locale, offline:AVAudioFormat? = nil) async throws {
        guard let installed = await Dictation.installed(for:locale) else { throw Problem("Install a local dictation language first or use Dictate.") }
        try Task.checkCancellation()
        let module = DictationTranscriber(locale:installed,preset:.progressiveLongDictation)
        let analyzer = SpeechAnalyzer(modules:[module])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith:[module]) else {
            throw Problem("No compatible dictation format.")
        }
        try Task.checkCancellation()
        guard !stopped else { throw CancellationError() }
        engine.attach(player)
        if offline != nil {
            try engine.enableManualRenderingMode(.offline,format:playback,maximumFrameCount:480)
        } else {
            guard AVCaptureDevice.authorizationStatus(for:.audio) == .authorized,
                  SFSpeechRecognizer.authorizationStatus() == .authorized else { throw Problem("Review microphone and speech access in Setup.") }
            try engine.inputNode.setVoiceProcessingEnabled(true)
        }
        engine.connect(player,to:engine.mainMixerNode,format:playback)
        let source = offline ?? engine.inputNode.outputFormat(forBus:0)
        guard source.channelCount>0,source.sampleRate>0,let converter = AVAudioConverter(from:source,to:format) else {
            throw Problem("No compatible audio input.")
        }
        let (buffers,writer) = AsyncStream.makeStream(of:AVAudioPCMBuffer.self,bufferingPolicy:.bufferingNewest(50))
        input = writer
        running = true
        let first = try await beginTurn(module,analyzer:analyzer)
        guard !stopped else { throw CancellationError() }
        // Keep the engine and the tap running across utterances. Pending audio queues
        // while the recognizer commits the last phrase, then enters a fresh turn.
        pump = Task { [weak self] in
            var turn = first
            var boundary = TurnBoundary()
            var ducking = SpeechDucking()
            for await b in buffers {
                guard let self, self.running, !Task.isCancelled else { return }
                guard b.format == source, let pcm = Self.convert(b,using:converter) else {
                    self.onFault("Audio input changed. Restart Live Talk."); return
                }
                if case .dropped = turn.sink.yield(AnalyzerInput(buffer:pcm)) {
                    self.onFault("Audio recognition fell behind."); return
                }
                if let data = b.floatChannelData?[0], b.frameLength>0 {
                    let n = Int(b.frameLength)
                    var energy:Float = 0
                    for i in 0..<n { energy += data[i]*data[i] }
                    let power=Double(energy)/Double(n), duration=Double(n)/b.format.sampleRate
                    let near=ducking.process(power:power,seconds:duration)
                    if near != self.ducked {
                        self.ducked=near
                        if near && self.speaking { self.duckCount+=1 }
                        self.player.volume=near ? 0.12 : 1
                        self.onVoice(near)
                    }
                    if boundary.ended(power:power,seconds:duration) {
                        turn.sink.finish()
                        do {
                            try await turn.analyzer.finalizeAndFinishThroughEndOfInput()
                            await self.results?.value
                            guard self.running, !Task.isCancelled else { return }
                            self.onTurnEnd()
                            guard self.running, !Task.isCancelled else { return }
                            let next = DictationTranscriber(locale:installed,preset:.progressiveLongDictation)
                            turn = try await self.beginTurn(next,analyzer:SpeechAnalyzer(modules:[next]))
                        } catch {
                            if !Task.isCancelled { self.onFault("Dictation interrupted.") }
                            return
                        }
                    }
                }
            }
            if self?.running == true { self?.onFault("Audio input fell behind. Restart Live Talk.") }
        }
        if offline == nil {
            // Never retain AVAudioEngine's reusable tap buffer.
            engine.inputNode.installTap(onBus:0,bufferSize:1024,format:source) { buffer,_ in
                guard let copy = AVAudioPCMBuffer(pcmFormat:buffer.format,frameCapacity:buffer.frameLength) else { return }
                copy.frameLength = buffer.frameLength
                let src = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
                let dst = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
                for i in src.indices {
                    if let from = src[i].mData, let to = dst[i].mData { memcpy(to,from,Int(src[i].mDataByteSize)) }
                }
                if case .dropped = writer.yield(copy) { writer.finish() }
            }
            tapped = true
        }
        try engine.start()
        if offline != nil {
            rendering = Task { [weak self] in
                while let self, self.running && !Task.isCancelled {
                    if let buffer = AVAudioPCMBuffer(pcmFormat:self.playback,frameCapacity:480) {
                        _ = try? self.engine.renderOffline(480,to:buffer)
                        if let data = buffer.floatChannelData?[0], (0..<Int(buffer.frameLength)).contains(where:{ abs(data[$0])>0.0001 }) {
                            self.outputFrames += Int(buffer.frameLength)
                        }
                    }
                    try? await Task.sleep(for:.milliseconds(20))
                }
            }
        }
    }

    @available(macOS 26,*)
    private func beginTurn(_ module:DictationTranscriber,analyzer:SpeechAnalyzer) async throws
        -> (sink:AsyncStream<AnalyzerInput>.Continuation,analyzer:SpeechAnalyzer) {
        let (samples,sink) = AsyncStream.makeStream(of:AnalyzerInput.self,bufferingPolicy:.bufferingNewest(100))
        finishInput = { sink.finish(); Task { await analyzer.cancelAndFinishNow() } }
        try await analyzer.start(inputSequence:samples)
        try Task.checkCancellation()
        guard running else { throw CancellationError() }
        results = Task { [weak self] in
            do {
                for try await part in module.results {
                    guard let self, self.running, !Task.isCancelled else { return }
                    let words = String(part.text.characters).trimmingCharacters(in:.whitespacesAndNewlines)
                    if !words.isEmpty {
                        if self.speaking { self.interrupted += 1; self.silence() }
                        self.onWords(words,part.isFinal)
                    }
                }
            } catch { if !Task.isCancelled { self?.onFault("Dictation interrupted.") } }
        }
        return (sink,analyzer)
    }

    func feed(_ buffer:AVAudioPCMBuffer) {
        if engine.isInManualRenderingMode { input?.yield(buffer) }
    }

    private static func convert(_ buffer:AVAudioPCMBuffer,using converter:AVAudioConverter) -> AVAudioPCMBuffer? {
        let format = converter.outputFormat
        let capacity = ceil(Double(buffer.frameLength)*format.sampleRate/buffer.format.sampleRate)+64
        guard let result = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(capacity)) else { return nil }
        var consumed = false
        let status = converter.convert(to:result,error:nil) { _, flag in
            if consumed { flag.pointee = .noDataNow; return nil }
            consumed = true
            flag.pointee = .haveData
            return buffer
        }
        return status == .error || result.frameLength == 0 ? nil : result
    }

    func speak(_ text:String) {
        guard running, !text.isEmpty, !Policy.sensitive(text) else { return }
        silence()
        speaking = true
        let id = outputID
        let utterance = AVSpeechUtterance(string:String(text.prefix(300)))
        utterance.voice = AVSpeechSynthesisVoice(language:text.range(of:"[一-龥]",options:.regularExpression) == nil ? "en-US":"zh-CN")
        synthesis = AVSpeechSynthesizer()
        speakerConverter = nil
        synthesis.write(utterance) { [weak self] audio in
            guard let buffer = audio as? AVAudioPCMBuffer else { return }
            Task { @MainActor in
                guard let self, self.outputID == id, self.running else { return }
                if buffer.frameLength <= 1 {
                    self.synthesized = true
                    if self.queued == 0 { self.speaking = false }
                    return
                }
                if self.speakerConverter?.inputFormat != buffer.format {
                    self.speakerConverter = AVAudioConverter(from:buffer.format,to:self.playback)
                }
                guard let converter = self.speakerConverter,
                      let pcm = Self.convert(buffer,using:converter) else { return }
                self.queued += 1
                self.player.scheduleBuffer(pcm,completionCallbackType:.dataPlayedBack) { _ in
                    Task { @MainActor in
                        guard self.outputID == id else { return }
                        self.queued -= 1
                        if self.queued == 0 && self.synthesized { self.speaking = false }
                    }
                }
                if !self.player.isPlaying && self.engine.isRunning { self.player.play() }
            }
        }
    }

    func silence() {
        outputID = UUID()
        speaking = false
        queued = 0
        synthesized = false
        synthesis.stopSpeaking(at:.immediate)
        if player.engine != nil { player.stop() }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        running = false
        ducked=false
        onVoice(false)
        silence()
        if tapped { engine.inputNode.removeTap(onBus:0); tapped = false }
        engine.stop()
        rendering?.cancel()
        results?.cancel()
        pump?.cancel()
        input?.finish()
        input = nil
        finishInput?()
        finishInput = nil
    }
}
