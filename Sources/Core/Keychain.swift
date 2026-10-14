import Foundation
import Security

/// Chaves de API guardadas no Keychain do macOS (nunca em ficheiros de texto).
enum APIKey: String, CaseIterable {
    case openrouter, anthropic, openai, groq
    var label: String {
        switch self {
        case .openrouter: return "OpenRouter"
        case .anthropic: return "Anthropic (Claude)"
        case .openai: return "OpenAI"
        case .groq: return "Groq"
        }
    }
}

enum Keychain {
    private static let service = "agency.syntec.VoiceAssistant"

    static func get(_ key: APIKey) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data, let s = String(data: data, encoding: .utf8), !s.isEmpty else { return nil }
        return s
    }

    @discardableResult
    static func set(_ key: APIKey, _ value: String) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
        ]
        SecItemDelete(base as CFDictionary)
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        var add = base
        add[kSecValueData as String] = Data(trimmed.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func has(_ key: APIKey) -> Bool { get(key) != nil }
}
