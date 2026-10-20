import Foundation
import Combine

enum TranscriptionProvider: String, CaseIterable, Identifiable {
    case local, openrouter, openai, groq
    var id: String { rawValue }
    var label: String {
        switch self {
        case .local: return "Local (Whisper no Mac)"
        case .openrouter: return "Nuvem: OpenRouter (Whisper e outros)"
        case .openai: return "Nuvem: OpenAI"
        case .groq: return "Nuvem: Groq (Whisper rápido)"
        }
    }
    var isCloud: Bool { self != .local }
}

enum CleanupProvider: String, CaseIterable, Identifiable {
    case off, appleLocal, openrouter, claudeAPI, claudeCode, openai
    var id: String { rawValue }
    var label: String {
        switch self {
        case .off: return "Desligada (só regras simples)"
        case .appleLocal: return "Local: Apple Intelligence"
        case .openrouter: return "Nuvem: OpenRouter"
        case .claudeAPI: return "Nuvem: Claude (chave Anthropic)"
        case .claudeCode: return "Nuvem: Claude Code (a tua subscrição)"
        case .openai: return "Nuvem: OpenAI"
        }
    }
    var isCloud: Bool { self != .off && self != .appleLocal }
}

enum BarPosition: String, CaseIterable, Identifiable {
    case bottom, top, left, right
    var id: String { rawValue }
    var label: String {
        switch self { case .bottom: return "Em baixo"; case .top: return "Em cima"; case .left: return "Esquerda"; case .right: return "Direita" }
    }
    var isVertical: Bool { self == .left || self == .right }
}

enum DictationLanguage: String, CaseIterable, Identifiable {
    case ptPT, en, auto
    var id: String { rawValue }
    var label: String {
        switch self {
        case .ptPT: return "Português (Portugal)"
        case .en: return "Inglês"
        case .auto: return "Automático"
        }
    }
    var whisperCode: String? {
        switch self {
        case .ptPT: return "pt"
        case .en: return "en"
        case .auto: return nil
        }
    }
}

enum LocalWhisperModel: String, CaseIterable, Identifiable {
    case turbo = "openai_whisper-large-v3-v20240930_turbo_632MB"
    case small = "openai_whisper-small_216MB"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .turbo: return "Preciso (large-v3 turbo, 632 MB)"
        case .small: return "Rápido (small, 216 MB)"
        }
    }
}

enum EnginePreset: String, CaseIterable, Identifiable {
    case allLocal, allCloud, mixed
    var id: String { rawValue }
    var label: String {
        switch self {
        case .allLocal: return "Tudo local"
        case .allCloud: return "Tudo na nuvem"
        case .mixed: return "Misto"
        }
    }
}

/// Preferências da app, guardadas em UserDefaults. Chaves de API ficam no Keychain (ver Keychain.swift).
final class Settings: ObservableObject {
    static let shared = Settings()
    private let d = UserDefaults.standard

    @Published var transcription: TranscriptionProvider { didSet { d.set(transcription.rawValue, forKey: "transcription") } }
    @Published var cleanup: CleanupProvider { didSet { d.set(cleanup.rawValue, forKey: "cleanup") } }
    @Published var commandProvider: CleanupProvider { didSet { d.set(commandProvider.rawValue, forKey: "commandProvider") } }
    @Published var localModel: LocalWhisperModel { didSet { d.set(localModel.rawValue, forKey: "localModel") } }
    @Published var bindings: [ShortcutAction: ShortcutBinding] { didSet { saveBindings() } }
    var dictationShortcut: Shortcut { bindings[.dictation]?.shortcut ?? .defaultDictation }
    @Published var language: DictationLanguage { didSet { d.set(language.rawValue, forKey: "language") } }
    @Published var fallbackToLocal: Bool { didSet { d.set(fallbackToLocal, forKey: "fallbackToLocal") } }
    @Published var useScreenContext: Bool { didSet { d.set(useScreenContext, forKey: "useScreenContext") } }
    @Published var enhanceElectronAX: Bool { didSet { d.set(enhanceElectronAX, forKey: "enhanceElectronAX") } }
    @Published var adaptToneToApp: Bool { didSet { d.set(adaptToneToApp, forKey: "adaptToneToApp") } }
    /// Instruções de limpeza escritas pela pessoa. Vazio = instruções da app. "${output}" marca onde entra o ditado.
    @Published var customCleanupPrompt: String { didSet { d.set(customCleanupPrompt, forKey: "customCleanupPrompt") } }
    @Published var useCustomCleanupPrompt: Bool { didSet { d.set(useCustomCleanupPrompt, forKey: "useCustomCleanupPrompt") } }
    @Published var personalStyle: String { didSet { d.set(personalStyle, forKey: "personalStyle") } }
    @Published var alwaysShowBar: Bool { didSet { d.set(alwaysShowBar, forKey: "alwaysShowBar") } }
    @Published var barPosition: BarPosition { didSet { d.set(barPosition.rawValue, forKey: "barPosition") } }
    @Published var showMenuBarIcon: Bool { didSet { d.set(showMenuBarIcon, forKey: "showMenuBarIcon") } }
    @Published var microphoneUID: String { didSet { d.set(microphoneUID, forKey: "microphoneUID") } }
    @Published var muteMeetingMicWhileDictating: Bool { didSet { d.set(muteMeetingMicWhileDictating, forKey: "muteMeetingMicWhileDictating") } }
    @Published var muteWhileDictating: Bool { didSet { d.set(muteWhileDictating, forKey: "muteWhileDictating") } }
    @Published var playSounds: Bool { didSet { d.set(playSounds, forKey: "playSounds") } }
    @Published var keepHistory: Bool { didSet { d.set(keepHistory, forKey: "keepHistory") } }
    @Published var learnFromCorrections: Bool { didSet { d.set(learnFromCorrections, forKey: "learnFromCorrections") } }
    @Published var keepAudio: Bool { didSet { d.set(keepAudio, forKey: "keepAudio") } }
    @Published var audioRetentionHours: Int { didSet { d.set(audioRetentionHours, forKey: "audioRetentionHours") } }
    @Published var historyRetentionDays: Int { didSet { d.set(historyRetentionDays, forKey: "historyRetentionDays") } }
    @Published var restoreClipboard: Bool { didSet { d.set(restoreClipboard, forKey: "restoreClipboard") } }
    @Published var claudeModel: String { didSet { d.set(claudeModel, forKey: "claudeModel") } }
    @Published var claudeCodeModel: String { didSet { d.set(claudeCodeModel, forKey: "claudeCodeModel") } }
    @Published var claudeCodePath: String { didSet { d.set(claudeCodePath, forKey: "claudeCodePath") } }
    @Published var openAITranscribeModel: String { didSet { d.set(openAITranscribeModel, forKey: "openAITranscribeModel") } }
    @Published var groqTranscribeModel: String { didSet { d.set(groqTranscribeModel, forKey: "groqTranscribeModel") } }
    @Published var openRouterModel: String { didSet { d.set(openRouterModel, forKey: "openRouterModel") } }
    @Published var openRouterCleanupProvider: String { didSet { d.set(openRouterCleanupProvider, forKey: "openRouterCleanupProvider") } }
    @Published var openRouterCommandModel: String { didSet { d.set(openRouterCommandModel, forKey: "openRouterCommandModel") } }
    /// Slug do fornecedor no OpenRouter (ex.: groq). Vazio = o OpenRouter escolhe.
    @Published var openRouterTranscribeProvider: String { didSet { d.set(openRouterTranscribeProvider, forKey: "openRouterTranscribeProvider") } }
    @Published var openRouterTranscribeModel: String { didSet { d.set(openRouterTranscribeModel, forKey: "openRouterTranscribeModel") } }
    @Published var openAIChatModel: String { didSet { d.set(openAIChatModel, forKey: "openAIChatModel") } }
    @Published var suggestMeetingReplies: Bool { didSet { d.set(suggestMeetingReplies, forKey: "suggestMeetingReplies") } }
    @Published var detectMeetings: Bool { didSet { d.set(detectMeetings, forKey: "detectMeetings") } }
    @Published var onboardingDone: Bool { didSet { d.set(onboardingDone, forKey: "onboardingDone") } }

    private init() {
        let d = UserDefaults.standard
        // O Whisper turbo do OpenRouter recusa keyterms[] (400); já se sabe, não é preciso descobrir no primeiro ditado.
        d.register(defaults: ["modelsWithoutKeyterms": ["openai/whisper-large-v3-turbo"]])
        let s: (String, String) -> String = { k, def in d.string(forKey: k) ?? def }
        let b: (String, Bool) -> Bool = { k, def in d.object(forKey: k) == nil ? def : d.bool(forKey: k) }
        // Predefinições = configuração do Nico a 14/10/2026 (para quem instala de novo, como o Rodrigo).
        transcription = TranscriptionProvider(rawValue: s("transcription", "openrouter")) ?? .openrouter
        cleanup = CleanupProvider(rawValue: s("cleanup", "openrouter")) ?? .openrouter
        commandProvider = CleanupProvider(rawValue: s("commandProvider", "openrouter")) ?? .openrouter
        localModel = LocalWhisperModel(rawValue: s("localModel", LocalWhisperModel.turbo.rawValue)) ?? .turbo
        func load(_ k: String) -> Shortcut? { d.data(forKey: k).flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) } }
        // Migração da escolha antiga (fn / Option direita / Command direita).
        let legacy: Shortcut = {
            switch d.string(forKey: "hotkey") {
            case "rightOption": return Shortcut(modifiers: .rightOption, keyCode: nil)
            case "rightCommand": return Shortcut(modifiers: .rightCommand, keyCode: nil)
            default: return .defaultDictation
            }
        }()
        var binds = ShortcutBinding.defaults
        let stored = d.dictionary(forKey: "shortcutBindings") as? [String: Data] ?? [:]
        if !stored.isEmpty {
            for (k, v) in stored {
                if let a = ShortcutAction(rawValue: k), let bind = try? JSONDecoder().decode(ShortcutBinding.self, from: v) { binds[a] = bind }
            }
        } else {
            // Migração das versões anteriores.
            // Só há migração se existir uma escolha antiga; numa instalação nova ficam as predefinições.
            if d.object(forKey: "dictationShortcut") != nil || d.object(forKey: "hotkey") != nil {
                binds[.dictation]?.shortcut = load("dictationShortcut") ?? legacy
            }
            if let c = load("commandShortcut") { binds[.command]?.shortcut = c }
            if let h = load("handsFreeShortcut") { binds[.handsFree] = ShortcutBinding(shortcut: h, enabled: true, activation: .toggle) }
        }
        bindings = binds
        language = DictationLanguage(rawValue: s("language", "ptPT")) ?? .ptPT
        fallbackToLocal = b("fallbackToLocal", false)
        useScreenContext = b("useScreenContext", true)
        enhanceElectronAX = b("enhanceElectronAX", true)
        adaptToneToApp = b("adaptToneToApp", true)
        personalStyle = s("personalStyle", "")
        customCleanupPrompt = s("customCleanupPrompt", Settings.defaultCustomPrompt)
        useCustomCleanupPrompt = b("useCustomCleanupPrompt", false)
        alwaysShowBar = b("alwaysShowBar", true)
        barPosition = BarPosition(rawValue: s("barPosition", "right")) ?? .right
        showMenuBarIcon = b("showMenuBarIcon", true)
        microphoneUID = s("microphoneUID", "")
        muteMeetingMicWhileDictating = b("muteMeetingMicWhileDictating", true)
        muteWhileDictating = b("muteWhileDictating", true)
        playSounds = b("playSounds", true)
        keepHistory = b("keepHistory", true)
        learnFromCorrections = b("learnFromCorrections", true)
        keepAudio = b("keepAudio", true)
        audioRetentionHours = d.object(forKey: "audioRetentionHours") == nil ? 24 : d.integer(forKey: "audioRetentionHours")
        historyRetentionDays = d.object(forKey: "historyRetentionDays") == nil ? 30 : d.integer(forKey: "historyRetentionDays")
        restoreClipboard = b("restoreClipboard", true)
        claudeModel = s("claudeModel", "claude-haiku-5-5")
        claudeCodeModel = s("claudeCodeModel", "haiku")
        claudeCodePath = s("claudeCodePath", "")
        openAITranscribeModel = s("openAITranscribeModel", "gpt-4o-transcribe")
        groqTranscribeModel = s("groqTranscribeModel", "whisper-large-v3-turbo")
        openAIChatModel = s("openAIChatModel", "gpt-4.1-mini")
        openRouterModel = s("openRouterModel", "anthropic/claude-haiku-5.5")
        openRouterCleanupProvider = s("openRouterCleanupProvider", "")
        openRouterCommandModel = s("openRouterCommandModel", "anthropic/claude-haiku-5.5")
        openRouterTranscribeProvider = s("openRouterTranscribeProvider", "groq")
        openRouterTranscribeModel = s("openRouterTranscribeModel", "openai/whisper-large-v3-turbo")
        suggestMeetingReplies = b("suggestMeetingReplies", false)
        detectMeetings = b("detectMeetings", true)
        onboardingDone = b("onboardingDone", false)
    }

    static var defaultCustomPrompt: String {
        guard let url = Bundle.main.url(forResource: "handy-prompt", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func saveBindings() {
        var out: [String: Data] = [:]
        for (k, v) in bindings { if let data = try? JSONEncoder().encode(v) { out[k.rawValue] = data } }
        d.set(out, forKey: "shortcutBindings")
    }

    func binding(_ a: ShortcutAction) -> ShortcutBinding { bindings[a] ?? ShortcutBinding.defaults[a]! }

    var preset: EnginePreset {
        if !transcription.isCloud && !cleanup.isCloud && !commandProvider.isCloud { return .allLocal }
        if transcription.isCloud && cleanup.isCloud && commandProvider.isCloud { return .allCloud }
        return .mixed
    }

    func apply(preset: EnginePreset) {
        switch preset {
        case .allLocal:
            transcription = .local; cleanup = .appleLocal; commandProvider = .appleLocal
        case .allCloud:
            transcription = .openrouter; cleanup = .openrouter; commandProvider = .openrouter
        case .mixed:
            transcription = .local; cleanup = .claudeCode; commandProvider = .claudeCode
        }
    }
}
