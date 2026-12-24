import AppKit
import AVFoundation
import Speech

/// Real local speech recognition with synthetic PCM only. No hardware tap,
/// foreground activation, cloud provider, or actions outside this process.
@main @MainActor enum VoiceInputRun {
    static func main() async {
        do {try await run()}
        catch {print("FAIL",error);exit(1)}
    }

    static func run() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        guard #available(macOS 26,*) else {exit(2)}
        let root=URL(fileURLWithPath:".build/voice-input")
        let request=try AVAudioFile(forReading:root.appendingPathComponent("request.aiff"))
        let stop=try AVAudioFile(forReading:root.appendingPathComponent("stop.aiff"))
        let clear=try AVAudioFile(forReading:root.appendingPathComponent("clear.aiff"))

        func feed(_ file:AVAudioFile,into stream:Duplex,format:AVAudioFormat,channel:Int,gain:Float) async throws {
            file.framePosition=0
            let data=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(file.length))!
            try file.read(into:data)
            let samples=data.floatChannelData![0]
            let ratio=data.format.sampleRate/format.sampleRate
            let size=1024
            for base in stride(from:0,to:Int(Double(data.frameLength)/ratio+format.sampleRate*1.7),by:size) {
                let pcm=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(size))!
                pcm.frameLength=pcm.frameCapacity
                for c in 0..<Int(format.channelCount) {pcm.floatChannelData![c].initialize(repeating:0,count:size)}
                for i in 0..<size {
                    let j=Int(Double(i+base)*ratio)
                    if j<Int(data.frameLength) {pcm.floatChannelData![channel][i]=samples[j]*gain}
                }
                stream.feed(pcm)
                try await Task.sleep(for:.milliseconds(21))
            }
        }

        for (name,gain,channels,index) in [("normal",Float(1),1,0),("soft",0.018,1,0),("second channel",1,2,1)] {
            let format=AVAudioFormat(standardFormatWithSampleRate:48000,channels:AVAudioChannelCount(channels))!
            let s=Session(),chat=Conversation(),composer=Voice()
            chat.composer=composer
            composer.locale=Locale(identifier:"zh-Hans_PK")
            composer.inputOnly=index==1
            chat.voice.locale=Locale(identifier:"en_US")
            s.live=true
            // An existing draft must receive the transcription without launching anything.
            s.draft="草稿"
            await chat.connect(s,offline:format,commands:true)
            guard let stream=chat.audio,chat.ready,stream.inputOnly==composer.inputOnly else {throw Problem(chat.issue)}
            try await feed(request,into:stream,format:format,channel:index,gain:gain)
            guard chat.audio==nil,chat.reply.isEmpty,s.draft.hasPrefix("草稿 打开计算器"),
                  s.steps==0,s.calls==0,!s.nearSpeech else {throw Problem("Voice turn failed: "+name)}
            print("PASS",name,"48 kHz input committed once to existing draft")
        }

        let s=Session(),chat=Conversation()
        s.live=true
        s.provider.local=false
        var handled=0
        s.presentCue={command,_,_ in
            guard command == .clear else {return false}
            handled+=1
            return Highlight.shared.present(command,frame:nil,target:nil)
        }
        chat.voice.locale=Locale(identifier:"zh_CN")
        chat.voice.inputOnly=true
        let format=AVAudioFormat(standardFormatWithSampleRate:48000,channels:2)!
        await chat.connect(s,offline:format,commands:true)
        guard let stream=chat.audio,chat.ready else {throw Problem(chat.issue)}
        stream.speak("This must stay silent")
        guard !stream.speaking else {throw Problem("Mic only started playback")}
        for _ in 0..<51 {
            let silence=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:4800)!
            silence.frameLength=4800
            for c in 0..<2 {silence.floatChannelData![c].initialize(repeating:0,count:4800)}
            stream.feed(silence)
            try await Task.sleep(for:.milliseconds(100))
        }
        guard chat.silentInput,s.phase == .ready,handled==0 else { throw Problem("Silent input was not detected") }
        print("PASS silence indicated without dispatch")
        try await feed(clear,into:stream,format:format,channel:1,gain:0.018)
        guard handled==1,s.phase == .finished,s.draft.isEmpty,s.calls==0,chat.ready,!chat.silentInput,
              stream.outputFrames==0 else {throw Problem("Did not dispatch the quiet command exactly once")}
        print("PASS quiet second-channel speech → one local clear command, no review, no model, no playback")
        try await feed(stop,into:stream,format:format,channel:0,gain:1)
        guard chat.audio==nil,handled==1,!s.nearSpeech else {throw Problem("Spoken stop failed")}
        print("PASS switched channels during the same stream and stopped")
    }
}
