import Foundation

/// Regras determinísticas, sempre aplicadas (com ou sem IA).
enum LocalRules {
    private static let fillers = ["hum", "humm", "hmm", "hã", "ãã", "éé", "ééé", "ahn", "uh", "erm"]
    // Só contam como hesitação seguidas de vírgula. «um,» e «é,» saíram (08/11): «Passo um, reserva» perdia o número
    // e «A resposta é, claramente, sim» perdia o verbo; a limpeza da IA trata das hesitações a sério.
    private static let ambiguousFillers = ["ã", "eh"]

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

    /// Recusa expansão excessiva ou meta-comentário, preservando a transcrição sem alterações.
    /// Os motivos são códigos fixos: podem ir para o diagnóstico sem expor o ditado.
    static func guardaLimpeza(transcricao: String, final: String) -> (texto: String, recusado: Bool, motivo: String) {
        var motivos: [String] = []
        if final.count * 5 > transcricao.count * 6 { motivos.append("crescimento") }
        let meta = #"(?im)(?<![\p{L}\p{N}_])(?:texto[ \t]+final|ditado)[ \t]*:|(?<![\p{L}\p{N}_])(?:mantenho|preciso[ \t]+de[ \t]+ver[ \t]+o[ \t]+que|vou[ \t]+manter|aqui[ \t]+está|segue[ \t]+o[ \t]+texto)(?![\p{L}\p{N}_])|^[ \t]*(?:texto[ \t]+final|ditado)(?![\p{L}\p{N}_])"#
        if final.range(of: meta, options: .regularExpression) != nil { motivos.append("meta_comentario") }
        return (motivos.isEmpty ? final : transcricao, !motivos.isEmpty, motivos.joined(separator: "+"))
    }

    /// A limpeza troca às vezes o «e» que a pessoa disse por «ou», «se» ou «mas» ("sete dias e não fazemos" ->
    /// "sete dias ou não fazemos", 30/10), o que muda o sentido. Volta o «e» da transcrição. Nos 80 ditados de
    /// 30/10, desfazer todas as trocas de palavras da limpeza estragava mais do que corrigia ("NIF" -> "MIF"),
    /// por isso só esta fica guardada.
    static func manterE(original: String, limpo: String) -> (texto: String, desfeitas: Int) {
        let a = tokens(original), b = tokens(limpo)
        let n = a.count, m = b.count
        guard n > 0, m > 0, n * m <= 4_000_000 else { return (limpo, 0) }
        let ka = a.map { dobrar($0.word) }, kb = b.map { dobrar($0.word) }
        var l = Array(repeating: Array(repeating: Int32(0), count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                l[i][j] = ka[i] == kb[j] ? l[i + 1][j + 1] + 1 : max(l[i + 1][j], l[i][j + 1])
            }
        }
        // Lacunas entre palavras iguais: (palavras da transcrição, índices das palavras da limpeza).
        var gaps: [(raw: [String], idx: [Int])] = []
        var i = 0, j = 0, ga: [String] = [], gb: [Int] = []
        func flush() { if !ga.isEmpty || !gb.isEmpty { gaps.append((ga, gb)) }; ga = []; gb = [] }
        while i < n || j < m {
            if i < n, j < m, ka[i] == kb[j] { flush(); i += 1; j += 1 }
            else if j < m, i == n || l[i][j + 1] >= l[i + 1][j] { gb.append(j); j += 1 }
            else { ga.append(a[i].word); i += 1 }
        }
        flush()
        let ns = limpo as NSString
        var out = limpo, desfeitas = 0
        // Do fim para o início, para os intervalos ainda valerem.
        for (raw, idx) in gaps.reversed() {
            guard raw.count == 1, dobrar(raw[0]) == "e", (1...2).contains(idx.count),
                  idx.allSatisfy({ ["ou", "se", "mas"].contains(kb[$0]) }) else { continue }
            desfeitas += 1
            let span = NSRange(location: b[idx[0]].range.location, length: NSMaxRange(b[idx.last!].range) - b[idx[0]].range.location)
            var novo = raw.joined(separator: " ")
            if let f = ns.substring(with: b[idx[0]].range).first, f.isUppercase, let r = novo.first, r.isLowercase {
                novo = r.uppercased() + novo.dropFirst()
            }
            out = (out as NSString).replacingCharacters(in: span, with: novo)
        }
        return (out, desfeitas)
    }

    /// "o João, e o André" -> "o João e o André". Regra de escrita do Rodrigo, em todo o texto colado.
    static func semVirgulaAntesDeE(_ text: String) -> String {
        text.replacingOccurrences(of: ",([ \\t]+)e(?=[ \\t])", with: "$1e", options: .regularExpression)
    }

    private static func tokens(_ s: String) -> [(word: String, range: NSRange)] {
        let ns = s as NSString
        let re = try! NSRegularExpression(pattern: "\\[\\[SNIPPET_\\d+\\]\\]|[\\p{L}\\p{N}](?:[\\p{L}\\p{N}'’-]*[\\p{L}\\p{N}])?")
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { (ns.substring(with: $0.range), $0.range) }
    }

    private static func dobrar(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_PT"))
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
