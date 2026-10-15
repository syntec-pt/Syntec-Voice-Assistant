import Foundation

protocol TextProcessor {
    var name: String { get }
    func complete(system: String, user: String) async throws -> String
}

enum Processors {
    static func make(_ p: CleanupProvider, command: Bool = false) -> TextProcessor? {
        switch p {
        case .off: return nil
        case .appleLocal: return AppleLocalProcessor()
        case .claudeAPI: return ClaudeAPIProcessor()
        case .claudeCode: return ClaudeCodeProcessor.shared
        case .openai: return OpenAIProcessor()
        case .openrouter: return OpenRouterProcessor(model: command ? Settings.shared.openRouterCommandModel : Settings.shared.openRouterModel)
        }
    }
}

/// Claude pela Messages API (raw HTTP; não há SDK oficial da Anthropic para Swift).
struct ClaudeAPIProcessor: TextProcessor {
    var name: String { "Claude \(Settings.shared.claudeModel)" }

    func complete(system: String, user: String) async throws -> String {
        guard let key = Keychain.get(.anthropic) else { throw EngineError("Falta a chave de API da Anthropic.") }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        let body: [String: Any] = [
            "model": Settings.shared.claudeModel,
            "max_tokens": 8000,
            "system": system,
            // Limpar texto não precisa de raciocínio longo: esforço baixo = resposta mais rápida.
            "output_config": ["effort": "low"],
            "messages": [["role": "user", "content": user]],
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw EngineError("Claude devolveu \(status): \(String(data: data, encoding: .utf8)?.prefix(300) ?? "")")
        }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw EngineError("Resposta inválida do Claude.") }
        if (obj["stop_reason"] as? String) == "refusal" { throw EngineError("O Claude recusou este pedido.") }
        let blocks = obj["content"] as? [[String: Any]] ?? []
        let text = blocks.filter { ($0["type"] as? String) == "text" }.compactMap { $0["text"] as? String }.joined()
        guard !text.isEmpty else { throw EngineError("O Claude não devolveu texto.") }
        return text
    }
}

struct OpenAIProcessor: TextProcessor {
    var name: String { "OpenAI \(Settings.shared.openAIChatModel)" }

    func complete(system: String, user: String) async throws -> String {
        guard let key = Keychain.get(.openai) else { throw EngineError("Falta a chave de API da OpenAI.") }
        var req = URLRequest(url: URL(string: "https://api.openai.com/v1/chat/completions")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let body: [String: Any] = [
            "model": Settings.shared.openAIChatModel,
            "max_completion_tokens": 4000,
            "messages": [["role": "system", "content": system], ["role": "user", "content": user]],
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw EngineError("OpenAI devolveu \(status): \(String(data: data, encoding: .utf8)?.prefix(300) ?? "")")
        }
        struct R: Decodable { struct C: Decodable { struct M: Decodable { let content: String? }; let message: M }; let choices: [C] }
        let text = try JSONDecoder().decode(R.self, from: data).choices.first?.message.content ?? ""
        guard !text.isEmpty else { throw EngineError("A OpenAI não devolveu texto.") }
        return text
    }
}

/// OpenRouter: API compatível com a da OpenAI, dá acesso ao Claude e a outros modelos com uma só chave.
struct OpenRouterProcessor: TextProcessor {
    var model: String = Settings.shared.openRouterModel
    var providerOverride: String? = nil
    var strictProvider = false
    var maxTokens = 4000
    var costMeter: CostMeter? = .shared
    var name: String { "OpenRouter \(model)" }

    func complete(system: String, user: String) async throws -> String {
        let p = (providerOverride ?? Settings.shared.openRouterCleanupProvider).trimmingCharacters(in: .whitespaces)
        return try await OpenRouter.chat(model: model, messages: [
            ["role": "system", "content": system], ["role": "user", "content": user],
        ], maxTokens: maxTokens, provider: p.isEmpty ? nil : p, allowFallbacks: !strictProvider, costMeter: costMeter)
    }
}

/// Soma o custo (USD) que o OpenRouter devolve em cada pedido do ditado em curso.
final class CostMeter: @unchecked Sendable {
    static let shared = CostMeter()
    private let lock = NSLock()
    private var total = 0.0
    func reset() { lock.lock(); total = 0; lock.unlock() }
    func add(_ v: Double?) { guard let v, v > 0 else { return }; lock.lock(); total += v; lock.unlock() }
    var value: Double { lock.lock(); defer { lock.unlock() }; return total }
    /// Lê `usage.cost` de uma resposta JSON do OpenRouter.
    func add(json data: Data) {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let u = o["usage"] as? [String: Any] else { return }
        add((u["cost"] as? NSNumber)?.doubleValue)
    }
}

enum OpenRouter {
    static func chat(model: String, messages: [[String: Any]], maxTokens: Int = 4000, provider: String? = nil, allowFallbacks: Bool = true, costMeter: CostMeter? = .shared) async throws -> String {
        guard let key = Keychain.get(.openrouter) else { throw EngineError("Falta a chave do OpenRouter.") }
        var req = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("Syntec Voice Assistant", forHTTPHeaderField: "X-Title")
        var body: [String: Any] = ["model": model, "max_tokens": maxTokens, "messages": messages]
        // Limpar texto não precisa de raciocínio longo.
        body["reasoning"] = ["effort": "low", "exclude": true]
        // Fornecedor preferido primeiro; se estiver em baixo, o OpenRouter usa outro em vez de falhar.
        if let provider {
            var preferences: [String: Any] = ["order": [provider], "allow_fallbacks": allowFallbacks]
            if !allowFallbacks { preferences["only"] = [provider] }
            body["provider"] = preferences
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw EngineError("OpenRouter devolveu \(status): \(String(data: data, encoding: .utf8)?.prefix(300) ?? "")")
        }
        costMeter?.add(json: data)
        struct R: Decodable { struct C: Decodable { struct M: Decodable { let content: String? }; let message: M }; let choices: [C] }
        let text = try JSONDecoder().decode(R.self, from: data).choices.first?.message.content ?? ""
        guard !text.isEmpty else { throw EngineError("O OpenRouter não devolveu texto.") }
        return text
    }
}
