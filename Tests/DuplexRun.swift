import AppKit
import AVFoundation

@main enum DuplexRun {
    @MainActor static func main() async {
        NSApplication.shared.setActivationPolicy(.accessory)
        guard #available(macOS 26,*) else { exit(1) }
        let chat = Conversation()
        let mandarin = CommandLine.arguments.contains("zh")
        chat.voice.locale = Locale(identifier:mandarin ? "zh_CN" : "en_US")
        let session = Session()
        session.live = true
        session.webMode = true
        session.provider.local = true
        func wait(_ name:String,seconds:Double = 60,_ condition:()->Bool) async throws {
            let deadline = Date().addingTimeInterval(seconds)
            while !condition() && Date() < deadline { try await Task.sleep(for:.milliseconds(100)) }
            guard condition() else { throw Problem("Timeout: "+name) }
        }
        func clip(_ name:String) throws -> AVAudioFile {
            let directory = mandarin ? ".build/v5/zh" : ".build/v4"
            return try AVAudioFile(forReading:URL(fileURLWithPath:directory+"/"+name+".aiff"))
        }
        func feed(_ name:String,_ stream:Duplex, untilPartial:Bool = false) async throws {
            let file = try clip(name)
            let format = file.processingFormat
            let size = AVAudioFrameCount(format.sampleRate/25)
            for _ in 0..<(Int(file.length)/Int(size)+1+65) {
                let b = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:size)!
                if file.framePosition < file.length { try file.read(into:b,frameCount:size) }
                else {
                    b.frameLength = size
                    for c in 0..<Int(format.channelCount) { b.floatChannelData![c].initialize(repeating:0,count:Int(size)) }
                }
                stream.feed(b)
                try await Task.sleep(for:.milliseconds(40))
                if untilPartial && !chat.reply.isEmpty { return }
            }
        }
        do {
            guard Duplex.isEcho("select west",of:"Please select West."),
                  Duplex.isEcho("请核对",of:"请核对这一步。"),
                  !Duplex.isEcho("choose east",of:"Choose West."),
                  !Duplex.isEcho("请停止！",of:"请停止。"),
                  !Duplex.isEcho("pause",of:"Please pause.") else {throw Problem("Echo filter interrupted a control")}
            guard Duplex.isEcho("繼續",of:"请继续执行"), Duplex.isEcho("继续执行",of:"继续，执行"),
                  Conversation.isPause("暫停。"),Conversation.isStop("別動"),Conversation.isPause("先暂停！"),Conversation.isPause("Hold on."),
                  !Duplex.isEcho("稍等一下",of:"请稍等一下"),
                  !Conversation.isPause("Do not pause") else { throw Problem("Pause was lost in echo filtering") }
            print("PASS own speech filtered, corrections and stop remain available")
            var gate=SpeechDucking()
            guard !gate.process(power:0.1,seconds:0.04), !gate.process(power:0,seconds:0.04),
                  gate.process(power:0.1,seconds:0.08),gate.process(power:0,seconds:0.2),
                  !gate.process(power:0,seconds:0.13) else {throw Problem("Unexpected ducking envelope")}
            print("PASS transient ignored, sustained signal ducked, quiet restored output")
            let file = try clip("correction")
            let edit = Session()
            edit.live = true
            edit.provider = Provider(endpoint:"http://127.0.0.1:1/v1/responses",model:"offline",edgeSites:"https://example.org")
            edit.draft = "Draft"
            await chat.connect(edit,offline:file.processingFormat,commands:true)
            guard chat.ready, let partial = chat.audio else { throw Problem("No offline input for typing") }
            try await feed("correction",partial,untilPartial:true)
            let words = chat.reply.trimmingCharacters(in:.whitespacesAndNewlines)
            chat.muteForTyping(edit)
            guard !edit.nearSpeech else {throw Problem("Typing left the session waiting for speech")}
            guard !words.isEmpty, edit.draft == "Draft " + words, chat.audio == nil,
                  edit.phase == .ready, edit.calls == 0, edit.steps == 0 else { throw Problem("Partial edit lost or executed") }
            print("PASS typing takes over a partial synthesized utterance without submitting the draft")
            try session.browser.open("")
            try await Task.sleep(for:.seconds(1))
            session.draft = "Expand Catalog and Filters. Select West for Region. Then press Show stock."
            session.start()
            try await wait("web controls") { session.phase == .sharing }
            session.share(session.shareID,continuous:true)
            try await wait("initial decision") { session.phase == .reviewing }
            guard let old = session.review, old.proposal.text == "West" else { throw Problem("Missing West") }
            let cancelled = Duplex()
            cancelled.stop()
            do {
                try await cancelled.start(locale:chat.voice.locale,offline:file.processingFormat)
                throw Problem("A stopped audio graph restarted")
            } catch is CancellationError { print("PASS cancelled startup stays closed") }
            await chat.connect(session,offline:file.processingFormat)
            guard chat.ready, let stream = chat.audio else { throw Problem("Audio not ready") }
            print("Duplex locale",chat.voice.locale.identifier)
            chat.progress(session)
            try await wait("rendering",seconds:8) { stream.outputFrames > 480 }
            let frames = stream.outputFrames
            try await feed("correction",stream)
            print("Duplex",stream.outputFrames,"rendered frames, interruptions",stream.interrupted,"phase",session.phase,chat.reply,chat.issue)
            guard stream.outputFrames > frames, stream.interrupted>0, stream.duckCount>0, !stream.ducked, session.steps == 2 else { throw Problem("No ducking, overlapping playback or approval bypass") }
            print("PASS near-end speech ducked playback before interruption",stream.duckCount)
            session.approve(old.id,confirmed:true)
            try await wait("revised plan",seconds:30) { session.phase == .reviewing && session.review?.id != old.id }
            guard let changed = session.review, changed.proposal.text=="East", changed.risk == .consequential else { throw Problem("Wrong revised plan") }
            print("PASS synthesized correction interrupted real PCM playback, rejected old approval, Apple model West → East")
            session.approve(changed.id,confirmed:true)
            try await wait("readback") { session.steps == 3 && session.phase != .observing }
            guard try await session.browser.view.evaluateJavaScript("document.querySelector('select').value") as? String == "East" else { throw Problem("Independent readback failed") }
            try await feed("stop",stream)
            try await wait("spoken stop",seconds:10) { session.phase == .stopped && chat.audio == nil }
            guard session.steps == 3, try await session.browser.view.evaluateJavaScript("document.querySelector('output').textContent") as? String == "Ready" else {
                throw Problem("Spoken stop did not protect the next action")
            }
            print("PASS continuous stream second utterance stopped task before next press, independent DOM East, microphone never attached")
        } catch {
            print("FAIL",error,session.phase,chat.reply,chat.issue)
            for e in session.events.suffix(9) { print(e.title,e.detail) }
            chat.close()
            exit(1)
        }
    }
}
