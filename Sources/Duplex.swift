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

    mutating func ended(power:Double, seconds:Double, recognized:Bool = false) -> Bool {
        let level = 10 * log10(max(power,1e-10))
        // A quiet speaker can be intelligible to the recognizer while never
        // crossing a fixed energy gate. Still require a trailing pause.
        let floor = max(-59,noise+9)
        if talking == 0 && !recognized && level < floor {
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
        let speech = recognized || talking >= 0.07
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
        if level>max(-56,floor+10) {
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

/// Use the same mono signal for recognition and turn detection. Interfaces
/// with multiple input channels may have silence on channel zero.
struct VoiceInput {
    let format: AVAudioFormat
    private var selected=0

    init(source:AVAudioFormat) throws {
        guard source.sampleRate>0, source.channelCount>0,
              source.commonFormat == .pcmFormatFloat32,
              let mono=AVAudioFormat(standardFormatWithSampleRate:source.sampleRate,channels:1)
        else { throw Problem("No compatible microphone input. Check the input device and retry.") }
        format=mono
    }

    mutating func read(_ buffer:AVAudioPCMBuffer) -> (samples:AVAudioPCMBuffer,power:Double)? {
        guard buffer.frameLength>0, let data=buffer.floatChannelData else {return nil}
        let frames=Int(buffer.frameLength),channels=Int(buffer.format.channelCount)
        let step=buffer.stride
        var best=0.0, power=0.0, index=selected
        for c in 0..<channels {
            var energy=0.0
            for i in 0..<frames {
                let x=Double(data[c][i*step])
                energy += x*x
            }
            if c==selected {power=energy}
            if energy>best {best=energy;index=c}
        }
        // Keep the current channel for small differences between microphones.
        if best>power*2 {selected=index;power=best}
        guard selected<channels,power.isFinite else {return nil}
        let mean=power/Double(frames)
        if buffer.format==format {return (buffer,mean)}
        guard let mono=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:buffer.frameLength),
              let dst=mono.floatChannelData?[0] else {return nil}
        mono.frameLength=buffer.frameLength
        for i in 0..<frames {dst[i]=data[selected][i*step]}
        return (mono,mean)
    }
}

/// One graph for far-end speech and processed near-end capture. The offline input
/// is used only by the synthetic acceptance test, never by the app UI.
@MainActor final class Duplex {
    struct DeviceUnavailable:Error {}
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var synthesis = AVSpeechSynthesizer()
    private var speakerConverter: AVAudioConverter?
    private let playback = AVAudioFormat(standardFormatWithSampleRate:24000,channels:1)!
    private var rendering: Task<Void,Never>?
    private var inputWatch:Task<Void,Never>?
    private var lastBuffer=ContinuousClock.now
    private var results: Task<Void,Never>?
    private var pump: Task<Void,Never>?
    private var finishInput: (() -> Void)?
    private var input: AsyncStream<AVAudioPCMBuffer>.Continuation?
    private var outputID = UUID()
    private var running = false
    private var stopped = false
    private var recognized = false
    private var tapped = false
    private(set) var outputFrames = 0
    private(set) var interrupted = 0
    private(set) var duckCount = 0
    private(set) var inputOnly=false
    private(set) var ducked = false
    var onVoice: (Bool)->Void = {_ in}
    var onSilentInput: (Bool)->Void = {_ in}
    private(set) var speaking = false
    private var queued = 0
    private var synthesized = false
    private var spokenCue = ""
    private var previousCue = ""
    private var previousUntil = ContinuousClock.now
    private var echoUntil = ContinuousClock.now
    // Hardware voice processing can still leak the assistant's own words.
    // Only suppress a literal fragment of our current or just-finished cue.
    // A stop or pause always takes precedence over echo filtering.
    static func isEcho(_ words:String, of cue:String) -> Bool {
        let phrase=Conversation.normalized(words)
        guard !phrase.isEmpty, !Conversation.isStop(words),
              !Conversation.isPause(words) else { return false }
        let reference=Conversation.normalized(cue)
        if phrase.contains(where: { $0.asciiValue == nil }) {
            return reference.replacingOccurrences(of:" ",with:"").contains(phrase.replacingOccurrences(of:" ",with:""))
        }
        return (" "+reference+" ").contains(" "+phrase+" ")
    }
    var onWords: (String,Bool) -> Void = { _,_ in }
    var onTurnEnd: () -> Void = {}
    var onFault: (String) -> Void = { _ in }

    @available(macOS 26,*)
    func start(locale:Locale, offline:AVAudioFormat? = nil, inputOnly:Bool=false) async throws {
        guard !stopped else {throw CancellationError()}
        self.inputOnly=inputOnly
        let installed = try await Dictation.prepare(locale)
        try Task.checkCancellation()
        let module = DictationTranscriber(locale:installed,preset:.progressiveLongDictation)
        let analyzer = SpeechAnalyzer(modules:[module])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith:[module]) else {
            throw Problem("No compatible dictation format.")
        }
        try Task.checkCancellation()
        guard !stopped else { throw CancellationError() }
        if offline != nil {
            try engine.enableManualRenderingMode(.offline,format:playback,maximumFrameCount:480)
        } else {
            guard AVCaptureDevice.authorizationStatus(for:.audio) == .authorized,
                  SFSpeechRecognizer.authorizationStatus() == .authorized else { throw Problem("Review microphone and speech access in Setup.") }
            if !inputOnly {
                do { try engine.inputNode.setVoiceProcessingEnabled(true) }
                catch {throw DeviceUnavailable()}
            }
        }
        if !inputOnly || offline != nil {
            engine.attach(player)
            engine.connect(player,to:engine.mainMixerNode,format:playback)
        }
        let source = offline ?? engine.inputNode.outputFormat(forBus:0)
        guard source.channelCount>0, source.sampleRate>0 else {throw DeviceUnavailable()}
        var signal=try VoiceInput(source:source)
        guard let converter = AVAudioConverter(from:signal.format,to:format) else {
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
            var silentDuration=0.0
            for await b in buffers {
                guard let self, self.running, !Task.isCancelled else { return }
                self.lastBuffer = .now
                guard b.format == source, let chunk=signal.read(b),
                      let pcm = Self.convert(chunk.samples,using:converter) else {
                    self.onFault("Audio input changed. Restart Live Talk."); return
                }
                guard case .enqueued = turn.sink.yield(AnalyzerInput(buffer:pcm)) else {
                    self.onFault("Audio recognition fell behind."); return
                }
                let power=chunk.power, duration=Double(b.frameLength)/b.format.sampleRate
                let wasSilent=silentDuration>=5
                silentDuration = power<1e-9 ? silentDuration+duration : 0
                if wasSilent != (silentDuration>=5) { self.onSilentInput(!wasSilent) }
                let near=ducking.process(power:power,seconds:duration)
                if near != self.ducked {
                    self.ducked=near
                    if near && self.speaking { self.duckCount+=1 }
                    if !inputOnly {self.player.volume=near ? 0.12 : 1}
                    self.onVoice(near)
                }
                if boundary.ended(power:power,seconds:duration,recognized:self.recognized) {
                    turn.sink.finish()
                    do {
                        try await turn.analyzer.finalizeAndFinishThroughEndOfInput()
                        await self.results?.value
                        guard self.running, !Task.isCancelled else { return }
                        self.recognized=false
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
        do {try engine.start()}
        catch {throw DeviceUnavailable()}
        if offline == nil {
            lastBuffer = .now
            inputWatch=Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for:.seconds(1)) } catch {return}
                    guard let self,self.running else {return}
                    if !self.engine.isRunning || self.lastBuffer.duration(to:.now) > .seconds(5) {
                        self.onFault("Microphone stream stopped. Check the input device or try Mic only in Settings.")
                        return
                    }
                }
            }
        }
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
                        self.recognized=true
                        if (self.speaking || ContinuousClock.now < self.echoUntil),
                           Self.isEcho(words,of:self.spokenCue) { continue }
                        if ContinuousClock.now < self.previousUntil,
                           Self.isEcho(words,of:self.previousCue) { continue }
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
        guard running, !inputOnly, !text.isEmpty, !Policy.sensitive(text) else { return }
        silence()
        // Queuing a fresh cue must not turn the tail of the old one into a command.
        previousCue=spokenCue
        previousUntil=echoUntil
        speaking = true
        spokenCue=String(text.prefix(300))
        let id = outputID
        let utterance = AVSpeechUtterance(string:spokenCue)
        utterance.voice = AVSpeechSynthesisVoice(language:text.range(of:"[一-龥]",options:.regularExpression) == nil ? "en-US":"zh-CN")
        synthesis = AVSpeechSynthesizer()
        speakerConverter = nil
        synthesis.write(utterance) { [weak self] audio in
            guard let buffer = audio as? AVAudioPCMBuffer else { return }
            Task { @MainActor in
                guard let self, self.outputID == id, self.running else { return }
                if buffer.frameLength <= 1 {
                    self.synthesized = true
                    if self.queued == 0 { self.finishPlayback() }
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
                        if self.queued == 0 && self.synthesized { self.finishPlayback() }
                    }
                }
                if !self.player.isPlaying && self.engine.isRunning { self.player.play() }
            }
        }
    }

    private func finishPlayback() {
        speaking=false
        echoUntil=ContinuousClock.now.advanced(by:.milliseconds(450))
    }

    func silence() {
        outputID = UUID()
        if speaking { finishPlayback() }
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
        inputWatch?.cancel()
        rendering?.cancel()
        results?.cancel()
        pump?.cancel()
        input?.finish()
        input = nil
        finishInput?()
        finishInput = nil
    }
}
