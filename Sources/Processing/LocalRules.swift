import Foundation

/// Regras determinísticas, sempre aplicadas (com ou sem IA).
enum LocalRules {
    // "um" e "é" são palavras normais em português: só contam como hesitação seguidas de vírgula.
    private static let fillers = ["hum", "humm", "hmm", "hã", "ãã", "éé", "ééé", "ahn", "uh", "erm"]
    private static let ambiguousFillers = ["um", "é", "ã", "eh"]

    /// Limpeza mínima quando a IA está desligada ou falhou.
    static func basicCleanup(_ text: String) -> String {
        var t = removeFillers(text)
        t = applyVoiceCommands(t)
        t = t.replacingOccurrences(of: "[ \\t]{2,}", with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: " +([,.;:!?])", with: "$1", options: .regularExpression)
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = t.first, first.isLowercase { t = first.uppercased() + t.dropFirst() }
        return t
    }

    /// Tira hesitações óbvias (também antes de mandar à IA, para ela ter menos ruído).
    static func removeFillers(_ text: String) -> String {
        var t = text
        for f in fillers {
            t = t.replacingOccurrences(of: "(?i)(^|[\\s,])\(f)[,.]?(?=\\s|$)", with: "$1", options: .regularExpression)
        }
        for f in ambiguousFillers {
            t = t.replacingOccurrences(of: "(?i)(^|[\\s,.])\(f),\\s*", with: "$1", options: .regularExpression)
        }
        t = t.replacingOccurrences(of: "[ \\t]{2,}", with: " ", options: .regularExpression)
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        return t
    }

    static func capitalizeStart(_ text: String) -> String {
        guard let i = text.firstIndex(where: { $0.isLetter }), text[i].isLowercase,
              text[text.startIndex..<i].allSatisfy({ !$0.isLetter && !$0.isNumber }) else { return text }
        return text.replacingCharacters(in: i...i, with: String(text[i]).uppercased())
    }

    static func applyVoiceCommands(_ text: String) -> String {
        var t = text
        let rules: [(String, String)] = [
            ("(?i)[,.]?\\s*novo par[aá]grafo[,.]?\\s*", "\n\n"),
            ("(?i)[,.]?\\s*nova linha[,.]?\\s*", "\n"),
        ]
        for (p, r) in rules { t = t.replacingOccurrences(of: p, with: r, options: .regularExpression) }
        return t
    }

    /// Troca as formas mal transcritas pela grafia do dicionário.
    static func applyDictionary(_ text: String, entries: [(term: String, variants: [String])]) -> String {
        var t = text
        for e in entries {
            for v in e.variants where !v.isEmpty {
                let pattern = "(?i)(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: v) + "(?![\\p{L}\\p{N}])"
                t = t.replacingOccurrences(of: pattern, with: NSRegularExpression.escapedTemplate(for: e.term), options: .regularExpression)
            }
            // Corrige também maiúsculas/minúsculas do próprio termo ("syntec" -> "Syntec").
            let pattern = "(?i)(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: e.term) + "(?![\\p{L}\\p{N}])"
            t = t.replacingOccurrences(of: pattern, with: NSRegularExpression.escapedTemplate(for: e.term), options: .regularExpression)
        }
        return t
    }

    /// Palavras quase iguais a um termo comprido do dicionário ("Arquivandos" -> "Arquivandus").
    /// Só para termos de uma palavra com 6 letras ou mais, onde uma letra trocada é quase sempre erro de transcrição.
    static func applyFuzzyTerms(_ text: String, terms: [String]) -> String {
        let long = terms.filter { $0.count >= 6 && !$0.contains(" ") }
        guard !long.isEmpty else { return text }
        var t = text
        let words = Set(CorrectionLearner.words(text).filter { $0.count >= 6 })
        for w in words {
            let fw = CorrectionLearner.fold(w)
            guard !long.contains(where: { CorrectionLearner.fold($0) == fw }),
                  let best = long.max(by: { CorrectionLearner.similarity(fw, CorrectionLearner.fold($0)) < CorrectionLearner.similarity(fw, CorrectionLearner.fold($1)) }),
                  CorrectionLearner.similarity(fw, CorrectionLearner.fold(best)) >= 0.85 else { continue }
            let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: w) + "(?![\\p{L}\\p{N}])"
            t = t.replacingOccurrences(of: pattern, with: NSRegularExpression.escapedTemplate(for: best), options: .regularExpression)
        }
        return t
    }

    /// Substitui gatilhos de snippets por marcadores [[SNIPPET_n]] antes da IA.
    static func extractSnippets(_ text: String, snippets: [(trigger: String, expansion: String)]) -> (String, [String: String]) {
        var t = text
        var map: [String: String] = [:]
        var n = 1
        for s in snippets.sorted(by: { $0.trigger.count > $1.trigger.count }) where !s.trigger.isEmpty {
            let words = s.trigger.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }
            let pattern = "(?i)(?<![\\p{L}\\p{N}])" + words.joined(separator: "[\\s,.]+") + "(?![\\p{L}\\p{N}])"
            guard t.range(of: pattern, options: [.regularExpression, .diacriticInsensitive]) != nil else { continue }
            let marker = "[[SNIPPET_\(n)]]"
            t = t.replacingOccurrences(of: pattern, with: marker, options: [.regularExpression, .diacriticInsensitive])
            map[marker] = s.expansion
            n += 1
        }
        return (t, map)
    }

    static func restoreSnippets(_ text: String, map: [String: String]) -> String {
        var t = text
        for (marker, value) in map {
            if t.contains(marker) { t = t.replacingOccurrences(of: marker, with: value) }
            else { t += (t.isEmpty ? "" : "\n") + value } // a IA perdeu o marcador: não perder o snippet
        }
        return t
    }

    /// Parte um ditado longo em blocos de ~`target` palavras, sempre num fim de frase,
    /// para a limpeza correr em paralelo. Sem pontuação, corta ao fim de 1,5 × `target`.
    static func splitForCleanup(_ text: String, target: Int) -> [String] {
        let words = text.split(separator: " ", omittingEmptySubsequences: true)
        guard words.count > target * 3 / 2 else { return [text] }
        let n = (words.count + target - 1) / target
        let size = words.count / n
        var blocks: [String] = [], current: [Substring] = []
        for w in words {
            current.append(w)
            let endsSentence = w.last.map { ".?!…".contains($0) } ?? false
            if blocks.count < n - 1, (current.count >= size && endsSentence) || current.count >= size * 3 / 2 {
                blocks.append(current.joined(separator: " ")); current = []
            }
        }
        if !current.isEmpty { blocks.append(current.joined(separator: " ")) }
        return blocks
    }

    /// Remove aspas ou blocos de código com que alguns modelos embrulham a resposta.
    static func stripWrapping(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("```") {
            t = t.replacingOccurrences(of: "^```[a-zA-Z]*\\n?", with: "", options: .regularExpression)
            t = t.replacingOccurrences(of: "\\n?```$", with: "", options: .regularExpression)
        }
        for (a, b) in [("\"", "\""), ("“", "”"), ("«", "»")] where t.hasPrefix(a) && t.hasSuffix(b) && t.count > 2 {
            let inner = t.dropFirst().dropLast()
            if !inner.contains(a) { t = String(inner) }
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
