import Foundation

protocol TranscriptionEngine {
    var name: String { get }
    func transcribe(samples: [Float], language: DictationLanguage, vocabulary: [String]) async throws -> String
}

struct EngineError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

enum TranscriptCleaner {
    /// Frases que o Whisper inventa sobre silêncio ou ruído.
    private static let hallucinations = [
        "obrigado.", "obrigada.", "obrigado por assistir", "legendas pela comunidade amara.org",
        "thank you.", "thanks for watching", "subtitles by the amara.org community", "...",
        "legendado por", "tchau.", "music", "[música]", "(música)", "[blank_audio]",
    ]

    static func clean(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let low = t.lowercased()
        if hallucinations.contains(where: { low == $0 || (low.hasPrefix($0) && low.count < $0.count + 3) }) { return "" }
        t = t.replacingOccurrences(of: "\\[[^\\]]*\\]", with: "", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
