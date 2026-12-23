import SwiftUI
import Carbon.HIToolbox

@MainActor
final class Companion {
    static let shared = Companion()
    private var registrations: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private var status: NSPanel?
    private var reveal: (() -> Void)?
    private weak var session: Session?
    private let signature: OSType = 0x544E444D

    func install(for session: Session, reveal: @escaping () -> Void) {
        self.session = session
        self.reveal = reveal
        guard handler == nil else { return }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let result = GetEventParameter(event,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),
                                           nil,MemoryLayout<EventHotKeyID>.size,nil,&key)
            guard result == noErr, key.signature == 0x544E444D else { return OSStatus(eventNotHandledErr) }
            let id = key.id
            Task { @MainActor in Companion.shared.invoke(id) }
            return noErr
        },1,&type,nil,&handler)
        guard result == noErr else { return }
        for (index,code) in [kVK_Space, kVK_ANSI_Period].enumerated() {
            var reference: EventHotKeyRef?
            let id = EventHotKeyID(signature:signature,id:UInt32(index+1))
            if RegisterEventHotKey(UInt32(code),UInt32(controlKey | optionKey | cmdKey),id,
                                   GetApplicationEventTarget(),0,&reference) == noErr, let reference {
                registrations.append(reference)
            }
        }
        session.hotKeysReady = registrations.count == 2
    }

    func invoke(_ id: UInt32) {
        if id == 1 { reveal?() }
        if id == 2 {
            NotificationCenter.default.post(name:.tandemStopVoice,object:nil)
            session?.stop()
        }
    }

    func update() {
        guard let session, session.live, session.phase.active, let screen = NSScreen.main else {
            status?.orderOut(nil)
            status = nil
            return
        }
        guard status == nil else { return }
        let area = screen.visibleFrame
        let panel = NSPanel(contentRect:NSRect(x:area.maxX-326,y:area.minY+18,width:308,height:60),
                            styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.level = .floating
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView:MiniControls(session:session))
        panel.orderFrontRegardless()
        status = panel
    }

    var showing: Bool { status?.isVisible == true }
}

private struct MiniControls: View {
    @ObservedObject var session: Session
    var body: some View {
        HStack(spacing:10) {
            Button { Companion.shared.invoke(1) } label: {
                VStack(alignment:.leading) {
                    Text("Tandem · " + session.phase.rawValue).fontWeight(.semibold)
                    Text(session.activeTarget?.name ?? "").foregroundStyle(.secondary)
                }.lineLimit(1).frame(maxWidth:.infinity,alignment:.leading)
            }.buttonStyle(.plain)
            Button { if session.phase == .paused { session.resume() } else { session.pause() } } label: {
                Image(systemName:session.phase == .paused ? "play.fill" : "pause.fill")
            }.accessibilityLabel(session.phase == .paused ? "Resume" : "Pause")
            Button("Stop",role:.destructive) { session.stop() }
        }.padding(12).frame(width:308,height:60).background(.regularMaterial,in:RoundedRectangle(cornerRadius:14))
    }
}

extension Notification.Name { static let tandemStopVoice = Notification.Name("TandemStopVoice") }
