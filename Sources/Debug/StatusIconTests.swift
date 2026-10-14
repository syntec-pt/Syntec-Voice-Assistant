import AppKit

/// --test-statusicon: liga o animador ao @Published real do controlador (como a app) e percorre
/// várias vezes ditar -> processar -> colado -> repouso, confirmando o modo e a opacidade em cada passo.
@MainActor
enum StatusIconTests {
    static func run() async -> Bool {
        let c = DictationController.shared
        let button = NSButton(title: "", target: nil, action: nil)
        var fakeLevel: Float = 0
        let anim = StatusIconAnimator(level: { fakeLevel })
        anim.reduceMotionOverride = false
        anim.bind(to: c.$phase, button: button) // exatamente o que a AppDelegate chama
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        var ok = true
        func check(_ label: String, _ cond: Bool) { print("\(cond ? "OK   " : "FALHA") \(label)"); ok = ok && cond }

        for round in 1...3 {
            c.setPhaseForSnapshot(.recording(.pushToTalk)); await wait(0.2)
            check("ronda \(round): a ouvir, modo voz", anim.mode == "voz" && anim.isAnimating)
            fakeLevel = 0; await wait(0.4)
            let quiet = button.alphaValue
            fakeLevel = 0.8; await wait(0.4)
            let loud = button.alphaValue
            check(String(format: "ronda %d: acende com a voz (silêncio %.2f, a falar %.2f)", round, quiet, loud), loud > quiet + 0.3 && quiet >= 0.45)
            c.setPhaseForSnapshot(.processing(.pushToTalk)); await wait(0.6)
            check("ronda \(round): a processar, pisca", anim.mode == "processar" && anim.isAnimating)
            c.setPhaseForSnapshot(.done("Colado")); await wait(0.15)
            check(String(format: "ronda %d: colado, opacidade normal (%.2f) e sem animação", round, button.alphaValue), anim.mode == "normal" && !anim.isAnimating && button.alphaValue == 1)
            c.setPhaseForSnapshot(.idle); await wait(0.15)
            check("ronda \(round): repouso, normal", anim.mode == "normal" && button.alphaValue == 1)
        }
        // Trocar de modo a meio não reinicia o brilho.
        c.setPhaseForSnapshot(.recording(.pushToTalk)); fakeLevel = 0.8; await wait(0.5)
        let before = button.alphaValue
        c.setPhaseForSnapshot(.recording(.command)); await wait(0.06)
        check(String(format: "trocar para comando não reinicia o brilho (%.2f -> %.2f)", before, button.alphaValue), button.alphaValue > before - 0.1)
        c.setPhaseForSnapshot(.idle); await wait(0.1)
        // Reduzir movimento: estados distintos e sem animação.
        anim.reduceMotionOverride = true
        c.setPhaseForSnapshot(.recording(.pushToTalk)); await wait(0.1)
        let rRec = button.alphaValue
        c.setPhaseForSnapshot(.processing(.pushToTalk)); await wait(0.1)
        check(String(format: "Reduzir movimento: a ouvir %.2f e a processar %.2f distintos, sem animação", rRec, button.alphaValue), rRec != button.alphaValue && !anim.isAnimating)
        c.setPhaseForSnapshot(.idle); await wait(0.1)
        anim.reduceMotionOverride = false
        // Cancelar a meio também tem de voltar ao normal.
        c.setPhaseForSnapshot(.recording(.handsFree)); await wait(0.2)
        c.setPhaseForSnapshot(.idle); await wait(0.15)
        check("cancelar a meio volta ao normal", !anim.isAnimating && button.alphaValue == 1)
        print(ok ? "TODOS OS TESTES PASSARAM" : "HÁ TESTES A FALHAR")
        return ok
    }
}
