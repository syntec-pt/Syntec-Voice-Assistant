import AppKit
import CoreAudio
import Network

/// Toda a política de retoma vive no controlador. As capturas só entregam PCM.
@MainActor
struct MeetingDependencies {
    var capture: (MeetingSource) -> any MeetingCapture = { source in
        if source == .microphone { return MeetingMicrophoneCapture() }
        return MeetingSystemCapture()
    }
    var transcribe: ([Float], DictationLanguage, [String]) async throws -> String = { samples, language, terms in
        try await OpenRouterTranscription(modelOverride: "x-ai/grok-stt-1.0",
            providerOverride: Settings.shared.openRouterTranscribeProvider)
            .transcribe(samples: samples, language: language, vocabulary: terms)
    }
    var now: () -> Date = { .now }
    var wait: (Double) async -> Void = { seconds in
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
    /// Tempo real máximo para desligar as fontes; não usa `wait`, que os testes adiantam.
    var stopLimit: Double = 10
    var vocabulary: () -> [String] = {
        let dict = TestOverrides.dictionary ?? DataStore.shared.dictionary().map { (term: $0.term, variants: $0.variants) }
        return dict.map(\.term)
    }
    var language: () -> DictationLanguage = { Settings.shared.language }
    var startIssue: () async -> String? = {
        let dictation = DictationController.shared
        if dictation.isBusy { return "Espera que o ditado termine." }
        if case .recording = dictation.phase { return "Termina o ditado antes de iniciar uma reunião." }
        let allowed = Permissions.microphone == .authorized ? true : await Permissions.requestMicrophone()
        if dictation.isBusy { return "Espera que o ditado termine." }
        if case .recording = dictation.phase { return "Termina o ditado antes de iniciar uma reunião." }
        guard allowed else { return "Autoriza o microfone nas Definições do Sistema para gravar a reunião." }
        guard Keychain.get(.openrouter) != nil else { return "Falta a chave do OpenRouter nas definições." }
        return nil
    }
    var liveRepliesEnabled: () -> Bool = { Settings.shared.suggestMeetingReplies }
    var replyNow: () -> Double = { ProcessInfo.processInfo.systemUptime }
    var replyWait: (Double) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }
    var reply: MeetingLiveReplies.Complete = { system, user in
        let meter = CostMeter()
        let processor = OpenRouterProcessor(model: "anthropic/claude-haiku-5.5", providerOverride: "google-vertex/europe",
            strictProvider: true, maxTokens: 320, costMeter: meter)
        let text = try await processor.complete(system: system, user: user)
        return MeetingLiveReplyResult(text: text, costUSD: meter.value)
    }
    var generateNotes: (String, String) async throws -> String = { system, user in
        try await OpenRouterProcessor(model: "anthropic/claude-haiku-5.5", providerOverride: "google-vertex/europe",
            strictProvider: true).complete(system: system, user: user)
    }
    var presentReply: (String, String) -> Void = { MeetingReplyPanel.shared.show(question: $0, answer: $1) }
    var hideReply: () -> Void = { MeetingReplyPanel.shared.hide() }
    /// Transcrição ao vivo do som do Mac, no próprio Mac. Os testes sem interface desligam-na.
    var liveTranscription: () -> Bool = { true }
}

enum MeetingNetworkError {
    static func matches(_ error: Error) -> Bool {
        let e = error as NSError
        guard e.domain == NSURLErrorDomain else { return false }
        return [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut,
                NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed,
                NSURLErrorInternationalRoamingOff, NSURLErrorDataNotAllowed].contains(e.code)
    }
}

/// Consultas HAL sem interface. Os valores UInt32 são definidos nos headers de Core Audio.
enum MeetingAudioProcesses {
    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }
    private static func value(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var property = address(selector), size = UInt32(MemoryLayout<UInt32>.size), result: UInt32 = 0
        guard AudioObjectGetPropertyData(object, &property, 0, nil, &size, &result) == noErr else { return nil }
        return result
    }
    static func inputBundleIDs() throws -> Set<String> {
        dispatchPrecondition(condition: .notOnQueue(.main))
        var property = address(kAudioHardwarePropertyProcessObjectList), size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        let sizeStatus = AudioObjectGetPropertyDataSize(system, &property, 0, nil, &size)
        guard sizeStatus == noErr else { throw NSError(domain: "CoreAudio", code: Int(sizeStatus)) }
        guard size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        let status = objects.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(system, &property, 0, nil, &size, $0.baseAddress!)
        }
        guard status == noErr else { throw NSError(domain: "CoreAudio", code: Int(status)) }
        var ids = Set<String>()
        for object in objects {
            guard let running = value(object, kAudioProcessPropertyIsRunningInput) else {
                throw EngineError("Não foi possível consultar o microfone dos processos de áudio.")
            }
            guard running == 1 else { continue }
            var bundleProperty = address(kAudioProcessPropertyBundleID)
            var bundle: Unmanaged<CFString>?
            var bundleSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            let bundleStatus = AudioObjectGetPropertyData(object, &bundleProperty, 0, nil, &bundleSize, &bundle)
            guard bundleStatus == noErr, let bundle else {
                throw NSError(domain: "CoreAudio", code: Int(bundleStatus))
            }
            ids.insert(bundle.takeRetainedValue() as String)
        }
        return ids
    }
    static func outputIsRunning() -> Bool {
        dispatchPrecondition(condition: .notOnQueue(.main))
        guard let device = value(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice),
              device != kAudioObjectUnknown else { return false }
        return value(device, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1
    }
}
