import Foundation

/// Silencia o som do Mac e o microfone do Meet/Zoom durante o ditado.
@MainActor
final class DictationAudioGuard {
    private let mute: @MainActor () -> Void
    private let restore: @MainActor () -> Void
    private var started = false
    private var micToken: UUID?
    private let meetingMic: MeetingMicrophoneMute?

    init(mute: @escaping @MainActor () -> Void = { SystemAudio.mute() },
         restore: @escaping @MainActor () -> Void = { SystemAudio.restore() },
         meetingMic: MeetingMicrophoneMute? = .shared) {
        self.meetingMic = meetingMic
        self.mute = mute; self.restore = restore
    }

    func begin() {
        guard !started else { return }
        started = true
        if Settings.shared.muteMeetingMicWhileDictating {
            let id = UUID(); micToken = id; meetingMic?.begin(id)
        }
    }

    func muteIfAllowed() {
        guard started, Settings.shared.muteWhileDictating else { return }
        mute()
    }

    func end() {
        guard started else { return }
        started = false
        if let micToken { meetingMic?.end(micToken); self.micToken = nil }
        restore()
    }
}
