import Foundation

/// "Syntec Voice Assistant" --test-learner: casos do que deve e não deve ser aprendido.
enum LearnerTests {
    static func run() -> Bool {
        typealias C = CorrectionLearner.Correction
        let cases: [(String, String, [C])] = [
            ("A campanha da prescrição está a correr bem.", "A campanha da Prescription está a correr bem.", [C(wrong: "prescrição", right: "Prescription")]),
            ("Fala com a sintec amanhã.", "Fala com a Syntec amanhã.", [C(wrong: "sintec", right: "Syntec")]),
            ("Vou pôr no linkedin hoje.", "Vou pôr no LinkedIn hoje.", [C(wrong: "linkedin", right: "LinkedIn")]),
            // Troca de sentido, não de grafia: não aprende.
            ("O resultado foi bom esta semana.", "O resultado foi ótimo esta semana.", []),
            // Frase reescrita: não aprende.
            ("Amanhã envio os números da campanha.", "Os relatórios seguem na sexta com tudo.", []),
            // Só acrescentou palavras: não aprende.
            ("Envio os números amanhã.", "Envio os números finais amanhã.", []),
            ("Sem alterações.", "Sem alterações.", []),
            // Nome próprio que a transcrição ouviu mal (ditado curto, texto todo trocado).
            ("Noche de Y.", "Nosceteipsum", [C(wrong: "Noche de Y", right: "Nosceteipsum")]),
            // Palavras normais com maiúscula de início de frase: não aprende.
            ("Depois vemos isso.", "E depois vemos isso.", []),
            // Troca por palavras que não se parecem na escrita: não se aprende sem a IA confirmar.
            ("Confirma só se o rider correu bem.", "Confirma só se o follow-up radar correu bem.", []),
            // Caso real de 14/10 que tinha sido aprendido por engano.
            ("Baixou a garantia que temos.", "vais so garantir que temos.", []),
        ]
        var ok = true
        for (a, b, want) in cases {
            let got = CorrectionLearner.corrections(from: a, to: b, isKnownWord: { !["Nosceteipsum", "Prescription", "Syntec", "LinkedIn"].contains($0) })
            let pass = got == want
            ok = ok && pass
            print("\(pass ? "OK   " : "FALHA") \(a) -> \(b): \(got.map { "\($0.wrong)->\($0.right)" })")
        }
        let fuzzy: [(String, String)] = [
            ("Arquivandos", "Arquivandus"),
            ("fala com a Prescriptian amanhã", "fala com a Prescription amanhã"),
            ("o ficheiro está pronto", "o ficheiro está pronto"),
        ]
        for (input, want) in fuzzy {
            let got = LocalRules.applyFuzzyTerms(input, terms: ["Arquivandus", "Prescription", "Syntec"])
            let pass = got == want
            ok = ok && pass
            print("\(pass ? "OK   " : "FALHA") aproximação: \(input) -> \(got)")
        }
        let caixa = "Olá\n\nPrimeiro vamos ver os criativos.\nSegundo o orçamento. Fim"
        let colado = "Primeiro vamos ver os criativos. Segundo o orçamento."
        let r = CorrectionLearner.locate(colado, in: caixa)
        let found = r.location != NSNotFound && (caixa as NSString).substring(with: r).hasPrefix("Primeiro") && (caixa as NSString).substring(with: r).hasSuffix("orçamento.")
        ok = ok && found
        print("\(found ? "OK   " : "FALHA") texto colado encontrado com quebras de linha trocadas")
        // Duvidosas vão à IA: duas palavras ouvidas mal, palavra mal ouvida, troca de sentido.
        let dv: [(String, String, [C])] = [
            ("Confirma só se o rider correu bem.", "Confirma só se o follow-up radar correu bem.", [C(wrong: "rider", right: "follow-up radar")]),
            ("Vamos ver o ponto de situação amanhã.", "Vamos ver o follow-up amanhã.", [C(wrong: "ponto de situação", right: "follow-up")]),
            ("O resultado foi bom esta semana.", "O resultado foi ótimo esta semana.", [C(wrong: "bom", right: "ótimo")]),
            ("Amanhã envio os números da campanha.", "Os relatórios seguem na sexta com tudo.", []),
        ]
        for (x, y, want) in dv {
            let got = CorrectionLearner.analyze(from: x, to: y).doubtful
            ok = ok && got == want
            print("\(got == want ? "OK   " : "FALHA") duvidosa: \(x) -> \(y): \(got.map { "\($0.wrong)->\($0.right)" })")
        }
        // Palavras comuns nunca entram no dicionário (27/10 aprendeu "e" -> "se").
        let comum = CorrectionLearner.analyze(from: "E a Kauffer, como está?", to: "Se a Kauffer, como está?")
        let semComum = comum.sure.isEmpty && comum.doubtful.isEmpty
        ok = ok && semComum
        print("\(semComum ? "OK   " : "FALHA") palavra comum não se aprende: \(comum)")
        // Palavras da língua trocadas por outras parecidas nunca se aprendem (auditoria de 08/11).
        let reais: [(String, String)] = [
            ("Nós podemos manter assim mesmo.", "Nós podermos manter assim mem."),
            ("Pode acontecer amanhã.", "Pode aconteceu amanhã."),
            ("Garanto que sim.", "Garante que sim."),
            ("Estudo isto amanhã.", "tudo isto amanhã."),
            ("A entrada está feita.", "A entrave está feita."),
        ]
        for (x, y) in reais {
            let r = CorrectionLearner.analyze(from: x, to: y, isKnownWord: { _ in true })
            let pass = r.sure.isEmpty && r.doubtful.isEmpty
            ok = ok && pass
            print("\(pass ? "OK   " : "FALHA") palavras da língua não se aprendem: \(x) -> \(y): \(r)")
        }
        let memReal = CorrectionLearner.analyze(from: "Faz isso mesmo.", to: "Faz isso mem.", isKnownWord: { $0 != "mem" })
        ok = ok && memReal.sure.isEmpty && memReal.doubtful.isEmpty
        print("\(memReal.sure.isEmpty && memReal.doubtful.isEmpty ? "OK   " : "FALHA") «mesmo» -> «mem» (palavra desconhecida, minúscula) não se aprende")
        // Nomes esperavam por uma 2.ª correção (29/11): «Kauffer» com maiúscula e «hetzner» desconhecida aprendem-se à primeira.
        let conhecidas: (String) -> Bool = { $0 != "hetzner" }
        let trocas: [(C, Bool)] = [
            (C(wrong: "Cough", right: "Kauffer"), false),
            (C(wrong: "headset", right: "hetzner"), false),
            (C(wrong: "mesmo", right: "mem"), true),
            (C(wrong: "specs", right: "packs"), true),
        ]
        for (c, espera) in trocas {
            let got = CorrectionLearner.isRealWordSwap(c, isKnownWord: conhecidas)
            ok = ok && got == espera
            print("\(got == espera ? "OK   " : "FALHA") «\(c.wrong)» -> «\(c.right)» \(espera ? "espera que se repita" : "aprende à primeira")")
        }
        // Números ou pontuação que o ditado não tinha não se aprendem («parte» -> «parte.535197», 29/11).
        let lixo = CorrectionLearner.analyze(from: "Faz a outra parte amanhã.", to: "Faz a outra parte.535197 amanhã.", isKnownWord: { _ in true })
        let semLixo = lixo.sure.isEmpty && lixo.doubtful.isEmpty
        ok = ok && semLixo
        print("\(semLixo ? "OK   " : "FALHA") «parte» -> «parte.535197» não se aprende: \(lixo)")
        // A caixa do Claude troca \n\n por \n: não é edição.
        let soEspacos = CorrectionLearner.squash("Olá.\n\nTudo bem?") == CorrectionLearner.squash("Olá.\nTudo bem?")
        ok = ok && soEspacos
        print("\(soEspacos ? "OK   " : "FALHA") quebras de linha trocadas não contam como edição")
        // Limpeza por blocos: nada se perde, cortes em fim de frase, ditados médios num só bloco.
        let frase = "uma duas três quatro cinco seis sete oito nove dez."
        let longo = Array(repeating: frase, count: 55).joined(separator: " ")
        let semPontos = Array(repeating: "palavra", count: 400).joined(separator: " ")
        let medio = Array(repeating: frase, count: 14).joined(separator: " ")
        let bl = LocalRules.splitForCleanup(longo, target: 100), bs = LocalRules.splitForCleanup(semPontos, target: 100)
        let blocos = bl.count == 6 && bl.joined(separator: " ") == longo && bl.allSatisfy { $0.hasSuffix(".") }
            && bs.joined(separator: " ") == semPontos && bs.allSatisfy { $0.split(separator: " ").count <= 150 }
            && LocalRules.splitForCleanup(medio, target: 100) == [medio]
        ok = ok && blocos
        print("\(blocos ? "OK   " : "FALHA") limpeza por blocos: \(bl.count) blocos, \(bs.map { $0.split(separator: " ").count })")
        // A limpeza trocou o «e» que foi dito (30/10): volta o «e»; o resto da limpeza fica.
        let es: [(String, String, String)] = [
            ("ou esperamos sete dias e não fazemos nada", "Ou esperamos sete dias ou não fazemos nada.", "Ou esperamos sete dias e não fazemos nada."),
            ("estás forte. E a calva, como é que tá", "Estás forte. Se a calva, como é que tá?", "Estás forte. E a calva, como é que tá?"),
            ("no MacBook e mesmo assim o iMac", "No MacBook, mas se mesmo assim o iMac", "No MacBook, e mesmo assim o iMac"),
            ("o formato e template", "O formato do template.", "O formato do template."),
            ("isto ou aquilo", "Isto ou aquilo.", "Isto ou aquilo."),
        ]
        for (raw, limpo, want) in es {
            let got = LocalRules.manterE(original: raw, limpo: limpo).texto
            ok = ok && got == want
            print("\(got == want ? "OK   " : "FALHA") «e» reposto: \(limpo) -> \(got)")
        }
        let virg = LocalRules.semVirgulaAntesDeE("O João, e o André, eu, é isso, e\tela, entre, e ela.")
        let virgOk = virg == "O João e o André, eu, é isso e\tela, entre e ela."
        ok = ok && virgOk
        print("\(virgOk ? "OK   " : "FALHA") sem vírgula antes de «e»: \(virg)")
        // Ditados legítimos que o filtro e as hesitações apagavam (auditoria de 08/11).
        let filtro: [(String, String)] = [
            (TranscriptCleaner.clean("Obrigado."), "Obrigado."),
            (TranscriptCleaner.clean("Vê o [A05] amanhã."), "Vê o [A05] amanhã."),
            (TranscriptCleaner.clean("[Música]"), ""),
            (TranscriptCleaner.clean("Thanks for watching!"), ""),
            (LocalRules.removeFillers("Passo um, reserva"), "Passo um, reserva"),
            (LocalRules.removeFillers("A resposta é, claramente, sim"), "A resposta é, claramente, sim"),
            (LocalRules.removeFillers("hmm, vamos lá"), "vamos lá"),
        ]
        for (got, want) in filtro {
            ok = ok && got == want
            print("\(got == want ? "OK   " : "FALHA") filtro: «\(got)» (esperado «\(want)»)")
        }
        print(ok ? "TODOS OS TESTES PASSARAM" : "TESTES A FALHAR")
        return ok
    }
}
