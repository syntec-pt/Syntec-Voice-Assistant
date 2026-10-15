import Foundation

/// Coordena o intervalo do microfone sem parar nenhuma das duas capturas.
@MainActor
final class DictationMeetingAudio {
    private let active: @MainActor () -> Bool
    private let open: @MainActor () -> Void
    private let close: @MainActor () -> Void
    private let mute: @MainActor () -> Void
    private let restore: @MainActor () -> Void
    private var started = false

    init(active: @escaping @MainActor () -> Bool = { MeetingController.shared.isActive },
         open: @escaping @MainActor () -> Void = { MeetingController.shared.dictationStarted() },
         close: @escaping @MainActor () -> Void = { MeetingController.shared.dictationEnded() },
         mute: @escaping @MainActor () -> Void = { SystemAudio.mute() },
         restore: @escaping @MainActor () -> Void = { SystemAudio.restore() }) {
        self.active = active; self.open = open; self.close = close
        self.mute = mute; self.restore = restore
    }

    func begin() {
        guard !started else { return }
        started = true
        if active() { open() }
    }

    func muteIfAllowed() {
        guard started, !active() else { return }
        mute()
    }

    func end() {
        guard started else { return }
        started = false
        close(); restore()
    }
}
