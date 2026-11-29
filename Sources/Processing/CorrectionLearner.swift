import AppKit
import ApplicationServices

/// Aprende com as correções da pessoa, como o Wispr Flow: depois de colar, observa a caixa de texto
/// e, mal uma palavra do ditado seja trocada por outra parecida ("prescrição" -> "Prescription") e a pessoa
/// pare de escrever um instante, grava-a no dicionário. Da vez seguinte a grafia certa sai sozinha.
/// Só lê a caixa onde colou; nunca lê campos de password.
@MainActor
final class CorrectionLearner {
    static let shared = CorrectionLearner()

    private var timer: Timer?
    private var element: AXUIElement?
    private var pid: pid_t = 0
    private var pasted = ""
    private var anchorBefore = ""
    private var anchorAfter = ""
    /// Posição (UTF-16) à volta da qual se lê a caixa, quando ela não devolve o texto todo.
    private var windowCenter = 0
    private var lastEdited: String?
    private var changedAt = Date()
    private var startedAt = Date()
    /// O que já foi gravado nesta observação (errado -> certo), para não repetir e para emendar
    /// quando a pessoa ainda estava a meio da palavra ("Prescri" e logo "Prescription").
    private var saved: [String: String] = [:]
    /// Muda a cada colagem, para uma tentativa de leitura atrasada não pegar no ditado seguinte.
    private var generation = 0
    /// Trocas duvidosas já perguntadas à IA nesta observação.
    private var asked: Set<String> = []

    private let watchSeconds: TimeInterval = 90
    /// Tempo sem mexer no texto para a correção contar como terminada.
    private let settleSeconds: TimeInterval = 1.2
    private let anchorLength = 40

    /// Chamado logo depois de colar.
    func watch(pasted text: String) {
        finish()
        guard Settings.shared.learnFromCorrections, !text.isEmpty,
              let app = NSWorkspace.shared.frontmostApplication else { return }
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appEl, 0.25)
        // O Cmd+V sintético demora um instante a chegar à app (mais num texto longo): tenta até ~2 s.
        generation += 1
        start(text: text, app: app, appEl: appEl, attempt: 1, generation: generation)
    }

    private func start(text: String, app: NSRunningApplication, appEl: AXUIElement, attempt: Int, generation: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, generation == self.generation else { return }
            let focused: AXUIElement? = Self.attr(appEl, kAXFocusedUIElementAttribute)
            if let focused, (Self.attr(focused, kAXSubroleAttribute) as String?) == (kAXSecureTextFieldSubrole as String) { return }
            let read = focused.flatMap { Self.readAround($0, center: nil, span: text.utf16.count) }
            let r = read.map { Self.locate(Self.norm(text), in: $0.text) } ?? NSRange(location: NSNotFound, length: 0)
            guard let focused, let read, r.location != NSNotFound else {
                if attempt < 5 { return self.start(text: text, app: app, appEl: appEl, attempt: attempt + 1, generation: generation) }
                if let read {
                    DiagLog.write("aprender: o texto colado não aparece na caixa de \(app.localizedName ?? "?") (\((read.text as NSString).length) caracteres lidos a partir de \(read.offset))")
                } else {
                    DiagLog.write("aprender: não consegui ler a caixa em \(app.localizedName ?? "?")")
                }
                return
            }
            let ns = read.text as NSString
            self.windowCenter = read.offset + r.location + r.length
            DiagLog.write("aprender: a observar a caixa em \(app.localizedName ?? "?")")
            let b = max(0, r.location - self.anchorLength)
            self.anchorBefore = ns.substring(with: NSRange(location: b, length: r.location - b))
            let a = r.location + r.length
            self.anchorAfter = ns.substring(with: NSRange(location: a, length: min(self.anchorLength, ns.length - a)))
            self.element = focused
            self.pid = app.processIdentifier
            self.pasted = Self.norm(text)
            self.lastEdited = nil
            self.saved = [:]
            self.startedAt = Date()
            self.timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.poll() }
            }
        }
    }

    /// Termina a observação (novo ditado, tempo esgotado ou a pessoa saiu da caixa) e aprende o que houver.
    func finish() {
        timer?.invalidate(); timer = nil
        learnNow()
        if let edited = lastEdited, Self.squash(edited) != Self.squash(pasted) { Self.keepStyleExample(before: pasted, after: edited) }
        element = nil; lastEdited = nil; pasted = ""; saved = [:]; asked = []
    }

    /// Grava as correções que ainda não estão gravadas.
    private func learnNow() {
        guard let edited = lastEdited, Self.squash(edited) != Self.squash(pasted) else { return }
        let (found, doubtful) = Self.analyze(from: pasted, to: edited, isKnownWord: Self.isKnownWord)
        for c in doubtful where asked.insert(c.wrong + "\u{1}" + c.right).inserted { judge(c) }
        let fresh = found.filter { saved[$0.wrong] != $0.right }
        if found.isEmpty, doubtful.isEmpty, timer == nil { DiagLog.write("aprender: houve edição, mas nenhuma troca de palavra que se aprenda") }
        guard !fresh.isEmpty else { return }
        Self.save(fresh, replacing: saved)
        for c in fresh { saved[c.wrong] = c.right }
        DictationController.shared.notify("Aprendido: " + fresh.map(\.right).joined(separator: ", "))
    }

    /// Pergunta à IA da limpeza se a troca é um erro de reconhecimento de voz. Se for, grava-a.
    private func judge(_ c: Correction) {
        guard let p = Processors.make(Settings.shared.cleanup) else { return }
        // Pergunta sobre o som, com exemplos dos dois lados: sem eles a IA dizia "erro" a tudo (testado a 15/10, 14 de 14 casos certos).
        let user = """
        Transcrito: «\(c.wrong)»
        Corrigido para: «\(c.right)»

        Pergunta: ditas em voz alta, as duas versões soam parecido (em português ou inglês), ao ponto de um \
        reconhecedor de voz confundir uma com a outra? Conta também um nome, marca ou termo estrangeiro que o \
        reconhecedor escreveu com palavras que soam igual, e a correção que junta uma palavra que o reconhecedor \
        não apanhou, desde que o resto soe parecido. Se o som é claramente diferente, é REESCRITA.
        Exemplos: «sintec» -> «Syntec»: ERRO. «tique toque» -> «TikTok»: ERRO. «bom» -> «excelente»: REESCRITA. \
        «segunda» -> «terça»: REESCRITA. «fazer» -> «tratar de»: REESCRITA. «marketing» -> «email marketing»: ERRO.
        Responde só ERRO ou REESCRITA.
        """
        Task {
            do {
                let out = try await p.complete(system: "Respondes só com uma palavra: ERRO ou REESCRITA.", user: user)
                let isError = out.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().hasPrefix("ERRO")
                DiagLog.write("aprender: «\(c.wrong)» -> «\(c.right)» \(isError ? "é erro de transcrição" : "é reescrita, não aprende") (IA)")
                guard isError else { return }
                // Troca entre palavras da língua: só entra quando a mesma correção aparece duas vezes.
                if Self.isRealWordSwap(c) {
                    let key = c.wrong.lowercased() + "\u{1}" + c.right.lowercased()
                    var seen = UserDefaults.standard.stringArray(forKey: Self.pendingKey) ?? []
                    guard seen.contains(key) else {
                        seen.append(key)
                        UserDefaults.standard.set(Array(seen.suffix(200)), forKey: Self.pendingKey)
                        DiagLog.write("aprender: «\(c.wrong)» -> «\(c.right)» fica à espera de se repetir (palavras da língua)")
                        return
                    }
                    UserDefaults.standard.set(seen.filter { $0 != key }, forKey: Self.pendingKey)
                }
                Self.save([c])
                DictationController.shared.notify("Aprendido: " + c.right)
            } catch {
                DiagLog.write("aprender: a IA não respondeu sobre «\(c.wrong)» (\(error.localizedDescription))")
            }
        }
    }

    private func poll() {
        guard let el = element else { return finish() }
        if Date().timeIntervalSince(startedAt) > watchSeconds { return finish() }
        // A pessoa mudou de app: o que estava a corrigir já está corrigido.
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != pid { return finish() }
        guard let read = Self.readAround(el, center: windowCenter, span: pasted.utf16.count) else { return finish() }
        let ns = read.text as NSString
        var start = 0
        if !anchorBefore.isEmpty {
            let r = ns.range(of: anchorBefore)
            guard r.location != NSNotFound else { return finish() }
            start = r.location + r.length
        }
        var end = ns.length
        if !anchorAfter.isEmpty {
            let r = ns.range(of: anchorAfter, options: [], range: NSRange(location: start, length: ns.length - start))
            guard r.location != NSNotFound else { return finish() }
            end = r.location
        }
        guard end >= start else { return finish() }
        let now = ns.substring(with: NSRange(location: start, length: end - start))
        // A caixa ficou vazia (mensagem enviada): aprende com o que lá estava antes de esvaziar.
        if now.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, lastEdited != nil { return finish() }
        if now != lastEdited { lastEdited = now; changedAt = Date(); return }
        // O texto parou de mudar: a correção está feita, aprende já.
        if Date().timeIntervalSince(changedAt) >= settleSeconds { learnNow() }
    }

    // MARK: Comparação

    struct Correction: Equatable { let wrong: String; let right: String }

    /// Trocas que se aprendem sem perguntar: uma palavra por outra parecida, maiúsculas, ou um nome próprio
    /// novo no lugar do que a transcrição ouviu mal ("Noche de Y" -> "Nosceteipsum").
    /// `isKnownWord` diz se uma palavra existe no dicionário da língua (nomes e marcas não existem).
    nonisolated static func corrections(from original: String, to edited: String,
                                        isKnownWord: (String) -> Bool = { _ in true }) -> [Correction] {
        analyze(from: original, to: edited, isKnownWord: isKnownWord).sure
    }

    /// `sure`: aprende-se já. `doubtful`: trocas pequenas (até 4 palavras) que tanto podem ser erro de
    /// transcrição ("rider" -> "follow-up radar") como mudança de sentido ("bom" -> "ótimo"); a IA decide.
    /// Uma frase reescrita não dá nenhuma das duas.
    nonisolated static func analyze(from original: String, to edited: String,
                                    isKnownWord: (String) -> Bool = { _ in true }) -> (sure: [Correction], doubtful: [Correction]) {
        let a = words(original), b = words(edited)
        guard !a.isEmpty, !b.isEmpty else { return ([], []) }
        var out: [Correction] = [], doubtful: [Correction] = []
        var changed = 0
        let runs = diff(a, b)
        for (oldRun, newRun) in runs {
            changed += max(oldRun.count, newRun.count)
            guard (1...4).contains(oldRun.count), (1...4).contains(newRun.count) else { continue }
            let wrong = oldRun.joined(separator: " "), right = newRun.joined(separator: " ")
            guard right.count >= 2, wrong != right else { continue }
            // Números ou pontuação que o ditado não tinha ("parte" -> "parte.535197", 29/11) vêm da caixa, não de um erro de voz.
            if right.contains(where: { ($0.isNumber || ($0.isPunctuation && !"-'’".contains($0))) && !wrong.contains($0) }) { continue }
            // Acrescentar ou tirar palavras à volta ("Depois" -> "E depois") não é corrigir a grafia.
            let fw = fold(wrong), fr = fold(right)
            if fw != fr, Set(oldRun.map(fold)).isSubset(of: Set(newRun.map(fold))) || Set(newRun.map(fold)).isSubset(of: Set(oldRun.map(fold))) { continue }
            let caseOnly = wrong.lowercased() == right.lowercased()
            let single = oldRun.count == 1 && newRun.count == 1
            let looksAlike = similarity(fold(wrong), fold(right)) >= 0.5
            let becameName = right.first?.isUppercase == true && wrong.first?.isUppercase != true
            // Uma só palavra com maiúscula que a língua não conhece: é um nome ou uma marca, aprende-se mesmo
            // que não se pareça com o que a transcrição ouviu.
            let newName = newRun.count == 1 && right.count >= 3 && right.contains(where: \.isUppercase) && !isKnownWord(right)
            if caseOnly { if right.contains(where: \.isUppercase) { out.append(Correction(wrong: wrong, right: right)) }; continue }
            // Trocar uma palavra comum ("e" -> "se") estraga todos os ditados seguintes: aconteceu a 27/10, 30 de 50 ditados.
            if single, commonWords.contains(fw) { continue }
            // Palavra que existe trocada por outra da língua ("mesmo" -> "mem", "podemos" -> "podermos",
            // "acontecer" -> "aconteceu"): aplicada a todos os ditados estraga frases certas (auditoria de 08/11).
            let realWords = !newName && oldRun.allSatisfy(isKnownWord)
                && (newRun.allSatisfy(isKnownWord) || !right.contains(where: \.isUppercase))
            if realWords && looksAlike { continue }
            if newName || (single && (looksAlike || becameName)) { out.append(Correction(wrong: wrong, right: right)) }
            else { doubtful.append(Correction(wrong: wrong, right: right)) }
        }
        // Várias trocas que mudam mais de 40% das palavras: é reescrita, não correção.
        // Uma troca só (num ditado curto pode ser o texto todo) continua a contar.
        if runs.count > 1, Double(changed) > 0.4 * Double(a.count) { return ([], []) }
        return (out, doubtful)
    }

    /// Palavras curtas e frequentes (já sem acentos nem maiúsculas) que nunca se trocam no dicionário.
    nonisolated static let commonWords: Set<String> = [
        "e", "a", "o", "as", "os", "se", "de", "do", "da", "dos", "das", "em", "no", "na", "nos", "nas",
        "um", "uma", "que", "ou", "ao", "aos", "por", "para", "pra", "com", "sem", "mas", "me", "te", "lhe",
        "eu", "tu", "ele", "ela", "ja", "so", "nao", "sim", "isto", "isso", "este", "esta", "esse", "essa",
        "deste", "desta", "desse", "dessa", "neste", "nesta", "nesse", "nessa", "ha", "foi", "ser", "ter", "mais",
        "the", "and", "or", "of", "to", "in", "on", "it", "is", "an", "i",
    ]

    nonisolated static func words(_ s: String) -> [String] {
        s.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" && $0 != "'" && $0 != "." })
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
            .filter { !$0.isEmpty }
    }

    /// Blocos alterados entre duas listas de palavras (pela maior subsequência comum).
    nonisolated static func diff(_ a: [String], _ b: [String]) -> [([String], [String])] {
        let n = a.count, m = b.count
        var l = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                l[i][j] = a[i] == b[j] ? l[i + 1][j + 1] + 1 : max(l[i + 1][j], l[i][j + 1])
            }
        }
        var i = 0, j = 0, out: [([String], [String])] = [], oldRun: [String] = [], newRun: [String] = []
        func flush() { if !oldRun.isEmpty || !newRun.isEmpty { out.append((oldRun, newRun)) }; oldRun = []; newRun = [] }
        while i < n || j < m {
            if i < n, j < m, a[i] == b[j] { flush(); i += 1; j += 1 }
            else if j < m, i == n || l[i][j + 1] >= l[i + 1][j] { newRun.append(b[j]); j += 1 }
            else { oldRun.append(a[i]); i += 1 }
        }
        flush()
        // Só interessam trocas (palavra por palavra), não palavras acrescentadas ou apagadas.
        return out.filter { !$0.0.isEmpty && !$0.1.isEmpty }
    }

    nonisolated static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_PT"))
    }

    /// 1 = igual, 0 = nada em comum (distância de Levenshtein normalizada).
    nonisolated static func similarity(_ x: String, _ y: String) -> Double {
        let a = Array(x), b = Array(y)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return 1 - Double(prev[b.count]) / Double(max(a.count, b.count))
    }

    nonisolated static let pendingKey = "learnerPendingSwaps"

    /// As duas versões são palavras da língua (não há nome nem marca a aprender).
    static func isRealWordSwap(_ c: Correction) -> Bool { isRealWordSwap(c, isKnownWord: isKnownWord) }

    /// O lado certo com maiúscula («Kauffer») ou desconhecido da língua («hetzner») é um nome: aprende-se à primeira (29/11).
    nonisolated static func isRealWordSwap(_ c: Correction, isKnownWord: (String) -> Bool) -> Bool {
        !c.right.contains(where: \.isUppercase) && words(c.wrong).allSatisfy(isKnownWord) && words(c.right).allSatisfy(isKnownWord)
    }

    /// Palavra conhecida em português ou inglês, pelo corretor do macOS.
    static func isKnownWord(_ w: String) -> Bool {
        let checker = NSSpellChecker.shared
        for lang in ["pt_PT", "pt", "en"] where checker.availableLanguages.contains(lang) {
            if checker.checkSpelling(of: w, startingAt: 0, language: lang, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound {
                return true
            }
        }
        return false
    }

    // MARK: Estilo

    nonisolated static let styleKey = "styleExamples"

    /// Guarda as últimas correções feitas a textos colados (antes -> depois), para a IA da limpeza
    /// seguir o gosto da pessoa: pontuação, palavras que prefere, como organiza listas.
    nonisolated static func keepStyleExample(before: String, after: String) {
        let a = before.trimmingCharacters(in: .whitespacesAndNewlines), b = after.trimmingCharacters(in: .whitespacesAndNewlines)
        // Texto escrito a seguir ao colado não é correção (30/10: a mensagem seguinte ficou como exemplo).
        let wa = words(a).count, wb = words(b).count
        guard a != b, wa >= 4, !b.isEmpty, a.count <= 1500, wb <= wa + max(3, wa / 5),
              Double(b.count) > 0.5 * Double(a.count), Double(b.count) < 2 * Double(a.count) else { return }
        var list = UserDefaults.standard.array(forKey: styleKey) as? [[String]] ?? []
        list.removeAll { $0.first == a }
        list.append([a, b])
        UserDefaults.standard.set(Array(list.suffix(6)), forKey: styleKey)
        DiagLog.write("estilo: guardado um exemplo de correção (\(list.suffix(6).count) no total)")
    }

    nonisolated static var styleExamples: [(before: String, after: String)] {
        (UserDefaults.standard.array(forKey: styleKey) as? [[String]] ?? []).compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil }
    }

    // MARK: Gravar

    private static func save(_ list: [Correction], replacing previous: [String: String] = [:]) {
        let ctx = DataStore.shared.context
        var existing = DataStore.shared.dictionary()
        for c in list {
            // Emenda o que foi gravado a meio da palavra nesta mesma correção.
            if let old = previous[c.wrong], let e = existing.first(where: { $0.term == old }),
               e.variants.map({ $0.lowercased() }) == [c.wrong.lowercased()] {
                ctx.delete(e); existing.removeAll { $0 === e }
            }
            if let e = existing.first(where: { $0.term.lowercased() == c.right.lowercased() }) {
                if e.term != c.right { e.term = c.right }
                if c.wrong.lowercased() != c.right.lowercased(),
                   !e.variants.contains(where: { $0.lowercased() == c.wrong.lowercased() }) {
                    e.spokenAs = (e.variants + [c.wrong]).joined(separator: ", ")
                }
            } else {
                let caseOnly = c.wrong.lowercased() == c.right.lowercased()
                ctx.insert(DictionaryEntry(term: c.right, spokenAs: caseOnly ? "" : c.wrong))
            }
            DiagLog.write("dicionário: aprendido \"\(c.wrong)\" -> \"\(c.right)\"")
        }
        try? ctx.save()
    }

    /// O texto acabado de colar já está na caixa em foco? Serve para só repor o clipboard depois de a app o ler.
    static func focusedFieldShows(_ text: String) -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication else { return false }
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appEl, 0.1)
        guard let focused: AXUIElement = attr(appEl, kAXFocusedUIElementAttribute),
              let read = readAround(focused, center: nil, span: text.utf16.count) else { return false }
        return locate(norm(text), in: read.text).location != NSNotFound
    }

    /// Texto da caixa. Se a app não devolver o texto todo no AXValue (a do Claude, feita em Chromium, corta
    /// aos 1000 caracteres), pede só o pedaço à volta do cursor ou do sítio onde se colou.
    private static func readAround(_ el: AXUIElement, center: Int?, span: Int) -> (text: String, offset: Int)? {
        let value: String? = attr(el, kAXValueAttribute)
        let total = (attr(el, kAXNumberOfCharactersAttribute) as NSNumber?)?.intValue
        if let v = value, total == nil || v.utf16.count >= total! {
            return v.utf16.count < 250_000 ? (norm(v), 0) : nil
        }
        guard let total else { return nil }
        var caret = total
        if center == nil, let rv: AXValue = attr(el, kAXSelectedTextRangeAttribute) {
            var r = CFRange(); if AXValueGetValue(rv, .cfRange, &r) { caret = r.location }
        }
        let c = center ?? caret
        let lo = max(0, c - span - 1500)
        var range = CFRange(location: lo, length: min(total - lo, span + 3000))
        guard range.length > 0, let rv = AXValueCreate(.cfRange, &range) else { return nil }
        var out: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(el, kAXStringForRangeParameterizedAttribute as CFString, rv, &out) == .success,
              let str = out as? String else { return nil }
        return (norm(str), lo)
    }

    /// Onde está o texto colado, aceitando que a app troque quebras de linha e espaços (o Claude troca).
    nonisolated static func locate(_ text: String, in value: String) -> NSRange {
        let ns = value as NSString
        let exact = ns.range(of: text, options: .backwards)
        if exact.location != NSNotFound { return exact }
        let parts = text.split(whereSeparator: { $0.isWhitespace }).map { NSRegularExpression.escapedPattern(for: String($0)) }
        guard !parts.isEmpty, let re = try? NSRegularExpression(pattern: parts.joined(separator: "\\s+")) else { return exact }
        return re.matches(in: value, range: NSRange(location: 0, length: ns.length)).last?.range ?? exact
    }

    /// Texto com os espaços e quebras de linha juntos, para a caixa do Claude (que troca \n\n por \n) não contar como edição.
    nonisolated static func squash(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Espaços não separáveis (que alguns editores põem) contam como espaços normais.
    nonisolated static func norm(_ s: String) -> String { s.replacingOccurrences(of: "\u{00A0}", with: " ") }

    private static func attr<T>(_ el: AXUIElement, _ name: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success, let v else { return nil }
        return v as? T
    }
}
