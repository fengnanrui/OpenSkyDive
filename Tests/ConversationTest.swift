import AppKit
import AVFoundation

@main enum ConversationTest {
    @MainActor static func main() async {
        NSApplication.shared.setActivationPolicy(.accessory)
        let chat = Companion.shared.conversation
        let s = Session()
        s.live = true
        s.webMode = true
        s.provider.local = true
        do {
            try s.browser.open("")
            try await Task.sleep(for:.seconds(1))
            s.draft = "Expand Catalog and Filters. Select West for Region."
            s.start()
            while s.phase == .observing { try await Task.sleep(for:.milliseconds(100)) }
            s.share(s.shareID,continuous:true)
            let deadline = Date().addingTimeInterval(140)
            while [.observing,.planning,.applying].contains(s.phase) && Date()<deadline { try await Task.sleep(for:.milliseconds(100)) }
            guard let old = s.review, old.proposal.operation == .choose, old.proposal.text == "West" else { throw Problem("Missing first plan") }
            Companion.shared.install(for:s) {}
            Companion.shared.update()
            try await Task.sleep(for:.milliseconds(400))
            chat.voice.locale = Locale(identifier:"en_US")
            var produced = false
            chat.speak(String(repeating:"Waiting for your next instruction. ",count:10)) { audio in
                if let pcm = audio as? AVAudioPCMBuffer, pcm.frameLength>0 {
                    Task { @MainActor in produced = true }
                }
            }
            for _ in 0..<100 where !produced { try await Task.sleep(for:.milliseconds(40)) }
            guard produced else { throw Problem("Synthesizer did not render PCM") }
            chat.voice.load(URL(fileURLWithPath:".build/v3/east.aiff"))
            for _ in 0..<300 where chat.voice.listening || chat.reply.isEmpty { try await Task.sleep(for:.milliseconds(100)) }
            print("Synthesized input",chat.reply,"output rendered",produced)
            guard produced, chat.reply.lowercased().contains("east"), !chat.speaking, s.phase == .paused, !s.automatic else { throw Problem("Speech interruption failed") }
            s.approve(old.id,confirmed:true)
            guard s.phase == .paused && s.steps == 2 else { throw Problem("Stale approval accepted") }
            print("PASS floating transcript paused task, no microphone or audible output, stale approval refused")
            chat.reply = "Choose East instead of West in Region."
            chat.send(s)
            while s.phase == .observing { try await Task.sleep(for:.milliseconds(100)) }
            guard s.phase == .sharing && !s.automatic else { throw Problem("Missing fresh observation") }
            s.share(s.shareID)
            while s.phase == .planning { try await Task.sleep(for:.milliseconds(100)) }
            guard let changed = s.review, changed.proposal.operation == .choose, changed.proposal.text == "East",
                  changed.id != old.id else { throw Problem("Wrong revised decision") }
            s.approve(changed.id,confirmed:true)
            while s.phase == .applying || s.phase == .observing { try await Task.sleep(for:.milliseconds(100)) }
            guard try await s.browser.view.evaluateJavaScript("document.querySelector('select').value") as? String == "East" else { throw Problem("Not applied") }
            print("PASS typed correction, fresh model plan West → East, independent readback")
            s.stop()
            Companion.shared.dismissReply()
        } catch {
            print("FAIL",error,s.review?.proposal as Any,s.phase)
            for e in s.events { print(e.title,e.detail) }
            exit(1)
        }
    }
}
