import Foundation
import FoundationModels

/// Modelo de linguagem da Apple Intelligence, a correr no próprio Mac (sem internet, sem custos).
struct AppleLocalProcessor: TextProcessor {
    var name: String { "Apple Intelligence (local)" }

    static var availabilityDescription: String {
        switch SystemLanguageModel.default.availability {
        case .available: return "Disponível"
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible: return "Este Mac não suporta Apple Intelligence"
            case .appleIntelligenceNotEnabled: return "Ativa a Apple Intelligence nas Definições do Sistema"
            case .modelNotReady: return "O modelo da Apple ainda está a descarregar"
            @unknown default: return "Indisponível"
            }
        }
    }

    static var isAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    /// Carrega o modelo enquanto a pessoa ainda está a falar.
    static func prewarm() {
        guard isAvailable else { return }
        LanguageModelSession().prewarm()
    }

    func complete(system: String, user: String) async throws -> String {
        guard Self.isAvailable else { throw EngineError("Apple Intelligence: \(Self.availabilityDescription).") }
        let session = LanguageModelSession(instructions: system)
        let response = try await session.respond(to: user)
        return response.content
    }
}
