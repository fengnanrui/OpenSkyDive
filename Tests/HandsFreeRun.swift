import SwiftUI
import AVFoundation

@main enum HandsFreeRun {
    @MainActor static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        guard #available(macOS 26,*), LocalModel.available,
              let calculator = AppChoice.suggested().first(where:{$0.id == "com.apple.calculator"}),
              calculator.running.isEmpty else {
            print("Requires the local model and a closed Calculator. Existing windows are not used.")
            exit(2)
        }
        let s = Session(), v = Voice(), chat = Conversation()
        s.live = true
        s.provider.local = true
        chat.voice.locale = Locale(identifier:"zh-Hans_PK")
        let host = NSHostingView(rootView:CommandBar(session:s,voice:v,chat:chat,settings:{},resize:{ _ in }))
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:302,height:48),styleMask:.borderless,backing:.buffered,defer:false)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = host
        window.orderFrontRegardless()
        func clip(_ name:String) throws -> AVAudioFile {
            try AVAudioFile(forReading:URL(fileURLWithPath:".build/bar/"+name+".aiff"))
        }
        func feed(_ name:String, stream:Duplex) async throws {
            let file = try clip(name)
            let format = file.processingFormat
            let frames = AVAudioFrameCount(format.sampleRate/25)
            for _ in 0..<(Int(file.length)/Int(frames)+51) {
                let pcm = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:frames)!
                if file.framePosition < file.length { try file.read(into:pcm,frameCount:frames) }
                else {
                    pcm.frameLength = frames
                    for c in 0..<Int(format.channelCount) { pcm.floatChannelData![c].initialize(repeating:0,count:Int(frames)) }
                }
                stream.feed(pcm)
                try await Task.sleep(for:.milliseconds(40))
            }
        }
        do {
            await chat.connect(s,offline:try clip("request").processingFormat,commands:true)
            guard let stream = chat.audio, chat.ready else { throw Problem("Audio did not start: " + chat.issue) }
            try await feed("request",stream:stream)
            for _ in 0..<60 where s.phase != .finished { try await Task.sleep(for:.milliseconds(100)) }
            guard let app = calculator.running.first, app.bundleURL?.resolvingSymlinksInPath() == calculator.url,
                  s.events.contains(where:{$0.detail == "PID " + String(app.processIdentifier)}) else { throw Problem("No app launch receipt") }
            defer { if !app.isTerminated { app.terminate() } }
            guard app.isActive, s.phase == .finished, s.steps == 1, s.review == nil, chat.ready else {
                throw Problem("Expected one foreground Calculator and an open speech stream")
            }
            print("PASS synthesized Mandarin → one real Calculator launch, no typing or approval, verified PID",app.processIdentifier)
            try await feed("stop",stream:stream)
            guard chat.audio == nil && s.steps == 1 else { throw Problem("Stop failed") }
            print("PASS second utterance muted the same continuous input")
            let lab = Process()
            lab.executableURL = URL(fileURLWithPath:FileManager.default.currentDirectoryPath + "/.build/bar/Lab")
            lab.arguments = ["--short"]
            try lab.run()
            defer { if lab.isRunning { lab.terminate() } }
            try await Task.sleep(for:.seconds(1))
            guard let demo = NSRunningApplication(processIdentifier:lab.processIdentifier),
                  demo.executableURL == lab.executableURL, let name = demo.localizedName else { throw Problem("Missing test window") }
            s.foreground = Target(id:demo.processIdentifier,name:name,launched:demo.launchDate)
            chat.voice.locale = Locale(identifier:"en_US")
            await chat.connect(s,offline:try clip("question").processingFormat,commands:true)
            guard let next = chat.audio, chat.ready else { throw Problem("No local speech") }
            try await feed("question",stream:next)
            for _ in 0..<450 where s.answer.isEmpty { try await Task.sleep(for:.milliseconds(100)) }
            guard s.calls > 0, s.steps == 0, s.answer.localizedCaseInsensitiveContains("Before") else {
                throw Problem("No independent answer from the title field")
            }
            print("PASS synthetic question → real AX controls → Apple model answer without clicks",s.answer)
            chat.close()
        } catch {
            print("FAIL",error,s.phase,s.caption,chat.reply,chat.issue)
            print(s.events.map { $0.title + " " + $0.detail })
            chat.close()
            exit(1)
        }
    }
}
