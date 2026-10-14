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
        print(ok ? "TODOS OS TESTES PASSARAM" : "TESTES A FALHAR")
        return ok
    }
}
