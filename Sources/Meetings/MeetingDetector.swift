import AppKit
import Combine

@MainActor
final class MeetingDetector: ObservableObject {
    static let shared = MeetingDetector()
    @Published private(set) var prompt: MeetingDetection.Prompt?
    private var state = MeetingDetection.State()
    private var timer: Timer?
    private var polling = false
    private let detectionQueue = AudioOperationQueue("reunião.deteção")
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
        guard !polling else { return }; polling = true
        Task { @MainActor in
            defer { polling = false }
            let controller = MeetingController.shared
            // O limite de 30 min funciona mesmo com a deteção de sugestões desligada ou HAL preso.
            await controller.checkAutoFinish(absentSince: nil, detectedApp: nil)
            do {
                let ids = try await detectionQueue.run { try MeetingAudioProcesses.inputBundleIDs() }
                if !controller.isActive {
                    detectedApp = nil; meetingID = nil
                } else if controller.current?.id != meetingID {
                    // Sem app já detetada no início manual, só se aplica o limite de 30 min.
                    detectedApp = state.since.keys.sorted().first
                    meetingID = controller.current?.id
                    state.absentSince = nil
                }
                state = MeetingDetection.update(state, ids: ids,
                    ownID: Bundle.main.bundleIdentifier ?? "agency.syntec.VoiceAssistant", now: .now,
                    recording: controller.isActive, detectedApp: detectedApp)
                await controller.checkAutoFinish(absentSince: state.absentSince, detectedApp: detectedApp)
                if Settings.shared.detectMeetings { present() }
            } catch {
                // Um erro HAL não é prova de que a app deixou de usar o microfone.
                state.absentSince = nil
                DiagLog.write("reunião: deteção indisponível: \(error.localizedDescription)")
            }
        }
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
