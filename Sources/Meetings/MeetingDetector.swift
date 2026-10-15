import AppKit
import Combine

@MainActor
final class MeetingDetector: ObservableObject {
    static let shared = MeetingDetector()
    @Published private(set) var prompt: MeetingDetection.Prompt?
    private var state = MeetingDetection.State()
    private var timer: Timer?
    private var detectedApp: String?
    private var meetingID: UUID?
    private var settingsObservation: AnyCancellable?

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        settingsObservation = Settings.shared.$detectMeetings.dropFirst().sink { [weak self] enabled in
            MainActor.assumeIsolated {
                if !enabled { self?.state = MeetingDetection.State(); self?.present() }
            }
        }
    }
    private func poll() {
        guard Settings.shared.detectMeetings else { return }
        let controller = MeetingController.shared
        if controller.current?.id != meetingID || !controller.blocksDictation { detectedApp = nil; meetingID = nil }
        state = MeetingDetection.update(state, ids: MeetingAudioProcesses.inputBundleIDs(),
            ownID: Bundle.main.bundleIdentifier ?? "agency.syntec.VoiceAssistant", now: .now,
            recording: controller.blocksDictation, detectedApp: detectedApp)
        present()
    }
    private func present() {
        prompt = state.prompt
        if prompt != nil { MeetingSuggestionPanel.shared.show() }
        else { MeetingSuggestionPanel.shared.hide() }
    }
    func dismiss() { state = MeetingDetection.dismiss(state); present() }
    func accept() {
        guard let prompt else { return }
        dismiss()
        switch prompt {
        case .start(let app):
            Task {
                let controller = MeetingController.shared
                guard controller.canStart else { return }
                await controller.start()
                if controller.state == .recording { detectedApp = app; meetingID = controller.current?.id }
                SettingsNavigation.shared.section = .meetings
                (NSApp.delegate as? AppDelegate)?.openSettings()
            }
        case .end:
            Task { await MeetingController.shared.finish() }
        }
    }
}
