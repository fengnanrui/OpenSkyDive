import SwiftUI
import AVFoundation
import Carbon.HIToolbox
@main enum CompanionTest {
    @MainActor static func hotKey(_ index: UInt32) throws {
        // Only send to this app's Carbon handler. Never post keys to the system.
        var event: EventRef?
        var key = EventHotKeyID(signature:0x544E444D,id:index)
        precondition(CreateEvent(nil, OSType(kEventClassKeyboard),UInt32(kEventHotKeyPressed),0,0,&event) == noErr)
        defer { ReleaseEvent(event) }
        precondition(SetEventParameter(event,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),MemoryLayout<EventHotKeyID>.size,&key) == noErr)
        precondition(SendEventToEventTarget(event,GetApplicationEventTarget()) == noErr)
    }
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let voice = Voice()
        voice.locale = Locale(identifier:"en_US")
        voice.load(URL(fileURLWithPath:".build/check/speech.aiff"))
        for _ in 0..<200 where voice.listening { try await Task.sleep(for:.milliseconds(100)) }
        print("Transcribed:",voice.transcript,voice.issue)
        guard voice.transcript.lowercased().contains("saturday adventures") else { throw Problem("Transcription failed") }
        let session = Session(delay:1_000_000)
        session.draft = voice.transcript
        session.start()
        try await Task.sleep(for:.milliseconds(200))
        guard let review = session.review, review.item.id == 1 else { throw Problem("No title proposal") }
        session.approve(review.id)
        try await Task.sleep(for:.milliseconds(200))
        precondition(session.note.title.lowercased().contains("saturday adventures"))
        print("PASS synthesized voice to local recognition and approved demo edit")
        var called = false
        Companion.shared.install(for:session) { called = true }
        precondition(session.hotKeysReady)
        try hotKey(1)
        try await Task.sleep(for:.milliseconds(100))
        precondition(called)
        session.live = true
        let pid = Int32(CommandLine.arguments[1])!
        guard let lab = NSRunningApplication(processIdentifier:pid), lab.executableURL?.lastPathComponent == "Lab" else { exit(1) }
        session.target = Target(id:pid,name:lab.localizedName!,launched:lab.launchDate)
        session.draft = "test"
        session.start()
        Companion.shared.update()
        precondition(Companion.shared.showing)
        for _ in 0..<50 where session.phase == .observing { try await Task.sleep(for:.milliseconds(80)) }
        precondition(session.phase == .sharing)
        try hotKey(2)
        try await Task.sleep(for:.milliseconds(200))
        Companion.shared.update()
        precondition(!Companion.shared.showing && session.phase == .stopped)
        print("PASS Carbon registration and application event delivery, AppKit floating panel lifecycle")
        if #available(macOS 26,*) {
            session.provider.local = true
            session.draft = "test again"
            session.start()
            Companion.shared.invoke(3)
            try await Task.sleep(for:.milliseconds(400))
            guard let panel = NSApp.windows.first(where:{ $0 is NSPanel && $0.isVisible && $0.styleMask.contains(.nonactivatingPanel) }) else {
                throw Problem("Reply panel missing")
            }
            let chat = Companion.shared.conversation
            chat.voice.locale = Locale(identifier:"en_US")
            let file = try AVAudioFile(forReading:URL(fileURLWithPath:".build/check/speech.aiff"))
            await chat.connect(session,offline:file.processingFormat)
            guard chat.ready else { throw Problem("Offline audio did not start") }
            func key(_ code:Int,_ modifiers:NSEvent.ModifierFlags,_ time:Double) {
                panel.sendEvent(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:modifiers,timestamp:time,
                    windowNumber:panel.windowNumber,context:nil,characters:"",charactersIgnoringModifiers:"",
                    isARepeat:false,keyCode:UInt16(code))!)
            }
            key(kVK_ANSI_D,.command,1)
            guard chat.audio == nil, session.phase == .paused else { throw Problem("Typing did not take over") }
            key(kVK_Escape,[],2)
            key(kVK_Escape,[],4)
            guard session.phase == .paused else { throw Problem("Unrelated Escape pressed") }
            key(kVK_Escape,[],4.4)
            guard session.phase == .stopped && !Companion.shared.showing else { throw Problem("Double Escape failed") }
            print("PASS reply panel Command-D from synthetic Live Talk to typing, local double Escape stop")
        }
    }
}
