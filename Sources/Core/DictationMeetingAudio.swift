import Foundation

/// Coordena o intervalo do microfone sem parar nenhuma das duas capturas.
@MainActor
final class DictationMeetingAudio {
    private let active: @MainActor () -> Bool
    private let capturing: @MainActor () -> Bool
    private let open: @MainActor () -> Void
    private let close: @MainActor () -> Void
    private let mute: @MainActor () -> Void
    private let restore: @MainActor () -> Void
    private var started = false
    private var micToken: UUID?
    private let meetingMic: MeetingMicrophoneMute?

    init(active: @escaping @MainActor () -> Bool = { MeetingController.shared.isActive },
         capturing: @escaping @MainActor () -> Bool = { MeetingController.shared.capturesMacAudio },
         open: @escaping @MainActor () -> Void = { MeetingController.shared.dictationStarted() },
         close: @escaping @MainActor () -> Void = { MeetingController.shared.dictationEnded() },
         mute: @escaping @MainActor () -> Void = { SystemAudio.mute() },
         restore: @escaping @MainActor () -> Void = { SystemAudio.restore() },
         meetingMic: MeetingMicrophoneMute? = .shared) {
        self.meetingMic = meetingMic
        self.active = active; self.capturing = capturing; self.open = open; self.close = close
        self.mute = mute; self.restore = restore
    }

    func begin() {
        guard !started else { return }
        started = true
        if Settings.shared.muteMeetingMicWhileDictating {
            let id = UUID(); micToken = id; meetingMic?.begin(id)
        }
        if active() { open() }
    }

    func muteIfAllowed() {
        guard started else { return }
        guard !capturing() else {
            DiagLog.write("som: não silenciado (motivo: reunião ativa)"); return
        }
        mute()
    }

    func end() {
        guard started else { return }
        started = false
        if let micToken { meetingMic?.end(micToken); self.micToken = nil }
        close(); restore()
    }
}
