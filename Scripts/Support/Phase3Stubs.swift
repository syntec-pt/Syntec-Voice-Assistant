// Dependências sem hardware, interface, SwiftData ou rede para o ensaio local da fase 3.
import Foundation
import Combine

struct EngineError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
enum DiagLog { static func write(_ text: String) { print(text) } }
enum AppPaths { static let support = FileManager.default.temporaryDirectory }
enum AudioArchive {
    static let folder = FileManager.default.temporaryDirectory
    static func reserveName() -> String { "teste.wav" }
    static func writeInBackground(_ samples: [Float], name: String) {}
}
enum DictationMode: String { case pushToTalk, handsFree, command }
@MainActor protocol HotkeyDelegate: AnyObject { var isBusy: Bool { get } }
@MainActor final class HotkeyMonitor { weak var delegate: (any HotkeyDelegate)?; func reset() {} }
struct DictationContext {
    var appName = "", bundleID = "", selectedText = ""
    var isSecureField = false, hasEditableFocus = false
    var properNouns: [String] { [] }
}
enum ContextReader { static func capture(readText: Bool, enhanceElectron: Bool) -> DictationContext { .init() } }
@MainActor final class CorrectionLearner {
    static let shared = CorrectionLearner()
    nonisolated static func words(_ text: String) -> [String] { fatalError() }
    nonisolated static func fold(_ text: String) -> String { fatalError() }
    nonisolated static func similarity(_ a: String, _ b: String) -> Double { fatalError() }
    func finish() {}
    func watch(pasted: String) {}
}
@MainActor final class OverlayController {
    static let shared = OverlayController()
    func show() { fatalError("Os testes não podem abrir interface") }
    func hide() { fatalError("Os testes não podem abrir interface") }
}
enum TextInserter {
    static func copySelection() async -> String { "" }
    static func paste(_ text: String, keepInClipboard: Bool) { fatalError("Os testes não podem colar texto") }
}
enum Prompts {
    static let commandSystem = ""
    static func commandUser(instruction: String, selection: String, context: DictationContext?) -> String { "" }
    static func cleanup(raw: String, context: DictationContext?, glossary: [String]) -> (String, String) { ("", "") }
}
final class Settings: ObservableObject {
    static let shared = Settings()
    @Published var microphoneUID = ""
    @Published var suggestMeetingReplies = false
    var muteMeetingMicWhileDictating = true
    var playSounds = false, muteWhileDictating = true, useScreenContext = false, enhanceElectronAX = false
    var fallbackToLocal = false
    var cleanup = CleanupProvider.off, commandProvider = CleanupProvider.off
    var language = DictationLanguage.ptPT
    var transcription = TranscriptionProvider.local
    var localModel = LocalWhisperModel.turbo
    var openRouterTranscribeProvider = "", openRouterModel = "", openRouterCommandModel = "", openRouterCleanupProvider = ""
    var claudeModel = "", openAIChatModel = ""
}
@MainActor final class DataStore {
    static let shared = DataStore()
    func dictionary() -> [DictionaryEntry] { [] }
    func snippets() -> [Snippet] { [] }
    func addHistory(_ entry: HistoryEntry) {}
}
struct WhisperKitEngine: TranscriptionEngine {
    var name: String { "Falso" }
    func transcribe(samples: [Float], language: DictationLanguage, vocabulary: [String]) async throws -> String { fatalError() }
}
struct OpenRouterTranscription: TranscriptionEngine {
    var modelOverride: String? = nil
    var providerOverride: String? = nil
    var name: String { "Falso" }
    func transcribe(samples: [Float], language: DictationLanguage, vocabulary: [String]) async throws -> String { fatalError() }
}
struct OpenAICompatibleTranscription: TranscriptionEngine {
    let provider: TranscriptionProvider
    var name: String { "Falso" }
    func transcribe(samples: [Float], language: DictationLanguage, vocabulary: [String]) async throws -> String { fatalError() }
}
final class LocalWhisper { static let shared = LocalWhisper(); func isDownloaded(_ model: LocalWhisperModel) -> Bool { false } }
struct AppleLocalProcessor: TextProcessor {
    static let isAvailable = false
    static func prewarm() {}
    var name: String { "Falso" }
    func complete(system: String, user: String) async throws -> String { fatalError() }
}
final class ClaudeCodeProcessor: TextProcessor {
    static let shared = ClaudeCodeProcessor()
    var name: String { "Falso" }
    func complete(system: String, user: String) async throws -> String { fatalError() }
}
enum APIKey { case openrouter, anthropic, openai }
enum Keychain { static func get(_ key: APIKey) -> String? { nil } }
final class MeetingLiveTranscriber {
    struct Final { let text: String; let audioEnd: Double; let delay: Double }
    init(onPartial: @escaping (String) -> Void, onFinal: @escaping (Final) -> Void) {}
    static func locale(for language: DictationLanguage) -> Locale { Locale(identifier: "pt_PT") }
    func start(locale: Locale) async throws {}
    func feed(_ samples: [Float]) {}
    func stop() async {}
}
enum Permissions {
    enum Microphone { case authorized }
    static let microphone = Microphone.authorized
    static func requestMicrophone() async -> Bool { true }
}
@MainActor final class MeetingReplyPanel {
    static let shared = MeetingReplyPanel()
    func show(question: String, answer: String) { fatalError("Os testes não podem abrir interface") }
    func hide() {}
}
@MainActor final class MeetingStore {
    static let shared = MeetingStore()
    var context: MeetingStore { self }
    var entries: [Any] = []
    init(inMemory: Bool = false) {}
    func insert<T>(_ value: T) { entries.append(value) }
    func save() throws {}
    func meetings() throws -> [Meeting] { entries.compactMap { $0 as? Meeting } }
    func allSegments() throws -> [MeetingSegment] { entries.compactMap { $0 as? MeetingSegment } }
    func segments(_ id: UUID) throws -> [MeetingSegment] { try allSegments().filter { $0.meetingID == id } }
    func notes(_ id: UUID) throws -> MeetingHumanNotes? { entries.compactMap { $0 as? MeetingHumanNotes }.first { $0.meetingID == id } }
    func generated(_ id: UUID) throws -> [MeetingGeneratedNotes] { entries.compactMap { $0 as? MeetingGeneratedNotes }.filter { $0.meetingID == id } }
    func gaps(_ id: UUID) throws -> [MeetingGap] { entries.compactMap { $0 as? MeetingGap }.filter { $0.meetingID == id } }
    func recover(folder: URL, now: Date) throws -> Set<UUID> { [] }
    @discardableResult func index(_ block: MeetingAudioBlock, meetingID: UUID) throws -> MeetingSegment {
        if let same = try allSegments().first(where: { $0.audioFile == block.filename }) { return same }
        let s = MeetingSegment(meetingID: meetingID, number: try allSegments().count + 1, source: block.source, start: block.start, end: block.end, audioFile: block.filename)
        insert(s); return s
    }
}
