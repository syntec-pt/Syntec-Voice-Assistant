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
        ]
        var ok = true
        for (a, b, want) in cases {
            let got = CorrectionLearner.corrections(from: a, to: b)
            let pass = got == want
            ok = ok && pass
            print("\(pass ? "OK   " : "FALHA") \(a) -> \(b): \(got.map { "\($0.wrong)->\($0.right)" })")
        }
        print(ok ? "TODOS OS TESTES PASSARAM" : "TESTES A FALHAR")
        return ok
    }
}
