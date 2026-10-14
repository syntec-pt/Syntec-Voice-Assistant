import Foundation

/// --print-settings: escreve as definições efetivas (sem chaves de API) para provar as predefinições de uma instalação nova.
enum SettingsDump {
    static func run() {
        let s = Settings.shared
        func bind(_ a: ShortcutAction) -> String {
            let b = s.binding(a)
            return "\(b.shortcut.displayName) · \(b.enabled ? "ligado" : "desligado") · \(b.activation.rawValue)"
        }
        let prompt = s.customCleanupPrompt
        let lines = [
            "transcription=\(s.transcription.rawValue)",
            "openRouterTranscribeModel=\(s.openRouterTranscribeModel)",
            "openRouterTranscribeProvider=\(s.openRouterTranscribeProvider)",
            "cleanup=\(s.cleanup.rawValue)",
            "openRouterModel=\(s.openRouterModel)",
            "openRouterCleanupProvider=\(s.openRouterCleanupProvider.isEmpty ? "(automático)" : s.openRouterCleanupProvider)",
            "commandProvider=\(s.commandProvider.rawValue)",
            "openRouterCommandModel=\(s.openRouterCommandModel)",
            "fallbackToLocal=\(s.fallbackToLocal)",
            "language=\(s.language.rawValue)",
            "useScreenContext=\(s.useScreenContext) enhanceElectronAX=\(s.enhanceElectronAX) adaptToneToApp=\(s.adaptToneToApp)",
            "useCustomCleanupPrompt=\(s.useCustomCleanupPrompt) promptIgualAoHandy=\(prompt == Settings.defaultCustomPrompt) promptChars=\(prompt.count)",
            "personalStyle.count=\(s.personalStyle.count)",
            "barPosition=\(s.barPosition.rawValue) alwaysShowBar=\(s.alwaysShowBar) muteWhileDictating=\(s.muteWhileDictating)",
            "keepHistory=\(s.keepHistory) historyRetentionDays=\(s.historyRetentionDays)",
            "modelsWithoutKeyterms=\(UserDefaults.standard.stringArray(forKey: "modelsWithoutKeyterms") ?? [])",
            "dictation=\(bind(.dictation))",
            "handsFree=\(bind(.handsFree))",
            "command=\(bind(.command))",
        ]
        print(lines.joined(separator: "\n"))
    }
}
