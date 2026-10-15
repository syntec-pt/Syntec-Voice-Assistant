import Foundation

@MainActor
enum MeetingReplyTests {
    private final class Clock {
        var time = 0.0
        var deadline: Double?
        var continuation: CheckedContinuation<Void, Never>?
        func wait(_ seconds: Double) async {
            deadline = time + seconds
            await withCheckedContinuation { continuation = $0 }
        }
        func advance(to value: Double) {
            time = value
            if let deadline, time >= deadline {
                self.deadline = nil
                let resume = continuation; continuation = nil; resume?.resume()
            }
        }
    }
    private final class Processor: TextProcessor {
        nonisolated var name: String { "Falso" }
        var calls: [String] = []
        var users: [String] = []
        var starts: [Double] = []
        var active = 0, maxActive = 0
        let clock: Clock
        var continuation: CheckedContinuation<String, Error>?
        init(clock: Clock) { self.clock = clock }
        func complete(system: String, user: String) async throws -> String {
            let data = try JSONSerialization.jsonObject(with: Data(user.utf8)) as! [String: Any]
            calls.append(data["pergunta"] as! String); users.append(user); starts.append(clock.time)
            active += 1; maxActive = max(maxActive, active)
            return try await withCheckedThrowingContinuation { continuation = $0 }
        }
        func release() {
            active -= 1
            let resume = continuation; continuation = nil; resume?.resume(returning: "Resposta curta.")
        }
    }

    static func run() async -> Bool {
        var ok = true
        func check(_ value: Bool, _ text: String) { print("\(value ? "OK" : "FALHA") \(text)"); ok = ok && value }
        let positives = ["Quanto custa", "Quando começa", "Como funciona", "Qual o prazo", "Quais os passos", "Porque mudou",
            "Porquê agora", "Onde fica", "Quem decide", "O que falta", "É possível avançar", "Podem enviar",
            "Pode confirmar", "Consegues ver", "Conseguem fazer", "What happened", "How much", "When is it",
            "Why now", "Can we", "Could you", "Do you know", "Is it ready", "O prazo é amanhã?", "  COMO fazemos?\n"]
        for text in positives { let text = text + " nesta reunião agora"; check(MeetingQuestion.matches(text), "pergunta: \(text.trimmingCharacters(in: .whitespacesAndNewlines))") }
        for text in ["", "   ", ".", " ?! ", "123?", "A reunião começa amanhã.", "Vamos enviar os dados.", "However we agreed.", "Candy is ready.", "Qualidade assegurada."] {
            check(!MeetingQuestion.matches(text), "controlo negativo de pergunta: \(text)")
        }
        for text in ["Quanto custa?", "Podes ajudar?", "Is it?", "certo", "right", "não é"] {
            check(!MeetingQuestion.matches(text), "menos de quatro palavras reprova: \(text)")
        }
        let real: [(String, Bool)] = [
            ("Tô agora a falar então pra testar pra ver se está a apanhar o como deve ser", false),
            ("e não parece estar a apanhar absolutamente nada", false),
            ("Bro tá aí um bug qualquer mano isso tá tipo a fazer uma cena contínua.", false),
            ("Se eu começar a falar agora será que ele apanha a minha parte ou só apanha tipo a tua parte e tá aí tipo um mega bug por alguma razão.", true),
            ("Um gajo tipo", false),
            ("então por que isso demora vai dar tempo.", true),
            ("até estivemos a falar ao mesmo tempo ah", false),
            ("talvez a talvez o problema é quando estamos a falar ao mesmo tempo.", false)]
        for (text, expected) in real { check(MeetingQuestion.matches(text) == expected, "frase real: \(text)") }
        for text in ["O prazo ficou combinado certo", "We can continue now right", "O prazo é amanhã não é"] {
            check(MeetingQuestion.matches(text), "marcador fraco final: \(text)")
        }
        for text in ["O certo seria enviar amanhã", "Right now we agree", "O prazo não é amanhã mas sexta", "Isto é cansativo e podescrer amanhã"] {
            check(!MeetingQuestion.matches(text), "marcador no meio ou parcial reprova: \(text)")
        }
        for marker in ["será que", "por que", "porque é que", "é que", "o que é que", "achas", "achas que", "sabes",
                       "sabes se", "percebes", "consegues", "podes", "tens", "têm", "queres", "dá para", "how about",
                       "do you", "are you", "would you", "isn't it"] {
            check(MeetingQuestion.matches("Nesta conversa \(marker) continuar amanhã"), "marcador em posição intermédia: \(marker)")
        }
        var sharedGate = MeetingLiveQuestion()
        sharedGate.update("Qual é o prazo?")
        check(sharedGate.meter(level: 0, seconds: 0.7, end: 10) != nil
              && sharedGate.candidate("Qual é o prazo?", end: 10) == nil, "silêncio seguido de final não duplica")
        var reverseGate = MeetingLiveQuestion()
        check(reverseGate.candidate("Qual é o prazo?", end: 10) != nil, "final dispara sem medidor")
        reverseGate.update("Qual é o prazo?")
        check(reverseGate.meter(level: 0, seconds: 0.7, end: 11) == nil, "final seguido de silêncio não duplica")
        var gate = MeetingLiveQuestion()
        gate.update("Qual é o prazo?")
        var early: String?
        for _ in 0..<6 { early = gate.meter(level: 0, seconds: 0.1) ?? early }
        check(early == nil && gate.meter(level: 0, seconds: 0.1) == "Qual é o prazo?", "sete janelas de 0,1 s cumprem 0,7 s sem erro de arredondamento")
        let clock = Clock()
        let fake = Processor(clock: clock)
        var enabled = true, shown: [String] = [], logs: [String] = [], thinking = false
        let replies = MeetingLiveReplies(enabled: { enabled }, now: { clock.time }, wait: { await clock.wait($0) },
            complete: { system, user in
                let text = try await fake.complete(system: system, user: user)
                return MeetingLiveReplyResult(text: text, costUSD: 0.001)
            }, present: { question, _ in shown.append(question) }, log: { logs.append($0) }, thinking: { thinking = $0 })
        func submit(_ question: String, source: MeetingSource = .system) {
            let phrase = MeetingLivePhrase(source: source, end: 100, text: question)
            replies.submit(phrase, context: [MeetingLivePhrase(source: .system, end: 9, text: "Antigo"),
                MeetingLivePhrase(source: .microphone, end: 20, text: "A proposta é de 120 euros."), phrase], notes: "Confirmar prazo")
        }
        submit("A reunião começa amanhã."); submit("Como fazemos esta parte?", source: .microphone)
        await settle { false }
        check(fake.calls.isEmpty, "frase afirmativa e pergunta de Eu não geram pedidos")
        enabled = false; submit("Quanto custa o plano?"); await settle { false }
        check(fake.calls.isEmpty, "interruptor desligado não gera pedidos")
        enabled = true; submit("Quanto custa o plano?")
        await settle { fake.calls.count == 1 }
        check(thinking && fake.calls == ["Quanto custa o plano?"], "primeira pergunta submetida gera um pedido")
        check(fake.users.first?.contains("120 euros") == true && fake.users.first?.contains("Confirmar prazo") == true
            && fake.users.first?.contains("Antigo") == false && fake.users.first?.contains("Outros") == true,
              "contexto de 90 s com ambas as fontes e notas humanas")
        guard fake.continuation != nil else { return false }
        fake.release(); await settle { shown.count == 1 }
        clock.advance(to: 1); submit("Quando começa a reunião?")
        await settle { clock.deadline != nil }
        clock.advance(to: 7.99); await settle { false }
        check(fake.calls.count == 1, "antes de 8 s não há segundo pedido")
        submit("Qual é o prazo?"); clock.advance(to: 8)
        await settle { fake.calls.count == 2 }
        check(fake.calls == ["Quanto custa o plano?", "Qual é o prazo?"], "a pergunta mais recente substitui a pendente durante a espera")
        guard fake.continuation != nil else { return false }
        submit("Quem decide este assunto?"); submit("Onde fica este local?"); clock.advance(to: 20)
        await settle { false }
        check(fake.calls.count == 2 && fake.active == 1, "não há pedidos simultâneos")
        fake.release(); await settle { fake.calls.count == 3 }
        check(fake.calls.last == "Onde fica este local?" && !fake.calls.contains("Quem decide este assunto?"), "substitui também enquanto o processador está ocupado")
        guard fake.continuation != nil else { return false }
        enabled = false; replies.reset(); enabled = true; submit("Can we continue now?"); clock.advance(to: 30)
        await settle { false }
        check(fake.calls.count == 3, "reativar aguarda pelo pedido cancelado que ainda está em curso")
        fake.release(); await settle { fake.calls.count == 4 }
        check(fake.maxActive == 1 && fake.calls.last == "Can we continue now?", "reativar mantém no máximo um pedido")
        guard fake.continuation != nil else { return false }
        enabled = false; replies.reset(); fake.release(); await settle { false }
        check(!thinking && shown == ["Quanto custa o plano?"], "não apresenta respostas ultrapassadas nem depois de desligar")
        check(zip(fake.starts, fake.starts.dropFirst()).allSatisfy { $1 - $0 >= 8 }, "todos os pedidos separados por pelo menos 8 s")
        check(logs.contains { $0.contains("resposta ao vivo:") && $0.contains("custo USD 0.001000") }, "regista duração e custo do próprio pedido")
        check(await provisional(), "perguntas provisórias através do controlador")
        check(await liveText(), "resultados sem letras são ignorados")
        return ok
    }
    private static func provisional() async -> Bool {
        var ok = true
        func check(_ value: Bool, _ title: String) { print("\(value ? "OK" : "FALHA") \(title)"); ok = ok && value }
        let clock = Clock(), store = MeetingStore(inMemory: true)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sva-provisorio-\(UUID())")
        let file = folder.appendingPathComponent("ao-vivo.tsv")
        defer { try? FileManager.default.removeItem(at: folder) }
        let fake = Processor(clock: clock)
        var enabled = true
        var dependencies = MeetingDependencies()
        dependencies.liveTranscription = { false }; dependencies.startIssue = { nil }
        dependencies.capture = { _ in MeetingFakeCapture(start: {}, stop: {}) }
        dependencies.liveRepliesEnabled = { enabled }
        dependencies.now = { Date(timeIntervalSince1970: clock.time) }
        dependencies.replyNow = { clock.time }; dependencies.replyWait = { await clock.wait($0) }
        dependencies.reply = { system, user in
            MeetingLiveReplyResult(text: try await fake.complete(system: system, user: user), costUSD: 0)
        }
        dependencies.presentReply = { _, _ in }; dependencies.hideReply = {}
        let controller = MeetingController(store: store, folder: folder, dependencies: dependencies, observeSystem: false)
        await controller.start()
        func meter(_ seconds: Double, level: Float = 0) {
            clock.advance(to: clock.time + seconds)
            controller.systemMeter(level: level, seconds: seconds, zero: level == 0)
        }
        controller.showLive(partial: "Quanto custa o plano?")
        controller.recordLive(.init(text: "Confirmado.", audioEnd: 0, delay: 8), offset: 0, file: file)
        meter(0.4); await settle { false }
        check(fake.calls.isEmpty, "0,4 s de silêncio não disparam")
        meter(0.3); await settle { fake.calls.count == 1 }
        check(controller.replyThinking && fake.calls == ["Quanto custa o plano?"], "0,7 s de silêncio disparam a pergunta provisória apesar da final antiga")
        guard fake.continuation != nil else { return false }
        fake.release(); await settle { false }
        controller.showLive(partial: "QUANTO custa o plano!!!")
        meter(9); await settle { false }
        controller.showLive(partial: "Quanto custa o plano anual?")
        meter(1); await settle { false }
        check(fake.calls.count == 1, "mesma pergunta e continuação não repetem após 8 s")
        controller.showLive(partial: "Quando começa a reunião?")
        meter(0.1, level: 0.02); meter(0.4)
        meter(0.1, level: 0.02); meter(0.4); await settle { false }
        check(fake.calls.count == 1, "som entre pausas impede acumular 0,4 mais 0,4 s")
        meter(0.3); await settle { fake.calls.count == 2 }
        check(fake.calls.last == "Quando começa a reunião?", "nova pergunta dispara com silêncio contínuo")
        guard fake.continuation != nil else { return false }
        fake.release(); await settle { false }
        controller.recordLive(.init(text: "Quanto custa o plano?", audioEnd: 0, delay: 11), offset: 0, file: file)
        meter(1); await settle { false }
        check(fake.calls.count == 2, "final antiga não repete pergunta após outra pergunta provisória")
        controller.showLive(partial: "A reunião começa amanhã."); meter(1)
        await settle { false }
        check(fake.calls.count == 2, "provisório afirmativo não dispara")
        enabled = false
        controller.showLive(partial: "Quem decide este assunto?"); meter(10)
        await settle { false }
        check(fake.calls.count == 2, "provisório com interruptor desligado não dispara")
        enabled = true
        clock.advance(to: clock.time + 10)
        let finalText = "então por que isso demora vai dar tempo"
        controller.recordLive(.init(text: finalText, audioEnd: clock.time, delay: 0), offset: 0, file: file)
        await settle { fake.calls.count == 3 }
        check(fake.calls.last == finalText && fake.calls.count == 3, "final do sistema dispara sem silêncio")
        guard fake.continuation != nil else { return false }
        fake.release(); await settle { false }
        controller.showLive(partial: finalText); meter(10); await settle { false }
        check(fake.calls.count == 3, "silêncio após final não duplica o pedido")
        await controller.pause(); enabled = true
        meter(10); await settle { false }
        check(fake.calls.count == 3, "pausa cancela deteção provisória")
        return ok
    }
    private static func liveText() async -> Bool {
        var ok = true
        func check(_ value: Bool, _ title: String) { print("\(value ? "OK" : "FALHA") \(title)"); ok = ok && value }
        for text in ["", " ", ".", "... ?!", "123", "123?", "\n\t"] {
            check(!MeetingLiveText.hasLetters(text), "sem letras: \(text.debugDescription)")
        }
        check(MeetingLiveText.hasLetters("É às 15h?") && MeetingLiveText.hasLetters("How much?"), "letras portuguesas e inglesas passam")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sva-texto-\(UUID())")
        let file = folder.appendingPathComponent("ao-vivo.tsv")
        defer { try? FileManager.default.removeItem(at: folder) }
        var calls = 0
        var dependencies = MeetingDependencies()
        dependencies.liveTranscription = { false }; dependencies.liveRepliesEnabled = { true }
        dependencies.startIssue = { nil }
        dependencies.capture = { _ in MeetingFakeCapture(start: {}, stop: {}) }
        dependencies.reply = { _, _ in calls += 1; return MeetingLiveReplyResult(text: "Resposta", costUSD: 0) }
        dependencies.presentReply = { _, _ in }; dependencies.hideReply = {}
        let controller = MeetingController(store: MeetingStore(inMemory: true), folder: folder,
                                           dependencies: dependencies, observeSystem: false)
        await controller.start()
        for text in [".", " ?! ", "123?", "  "] {
            controller.showLive(partial: text)
            controller.recordLive(.init(text: text, audioEnd: 1, delay: 0.1), offset: 0, file: file)
            controller.systemMeter(level: 0, seconds: 1, zero: true)
        }
        await settle { false }
        check(controller.liveText.isEmpty && !FileManager.default.fileExists(atPath: folder.path) && calls == 0,
              "pontuação e espaços não chegam à UI, TSV nem processador")
        controller.showLive(partial: "Qual é o prazo?")
        controller.showLive(partial: ".")
        check(controller.liveText == "Qual é o prazo?", "provisório sem letras preserva último texto legível")
        controller.recordLive(.init(text: "Qual é o prazo?", audioEnd: 2, delay: 0.1), offset: 0, file: file)
        let saved = try? String(contentsOf: file, encoding: .utf8)
        controller.recordLive(.init(text: ".", audioEnd: 3, delay: 0.1), offset: 0, file: file)
        check(saved?.contains("Qual é o prazo?") == true && saved == (try? String(contentsOf: file, encoding: .utf8))
              && controller.liveText == "Qual é o prazo?", "final válido fica no TSV e final sem letras não o altera")
        controller.systemMeter(level: 0, seconds: 0.7, zero: true)
        await settle { calls == 1 }
        check(calls == 1, "pergunta com letras continua a chegar ao processador")
        await controller.pause()
        return ok
    }
    private static func settle(_ done: () -> Bool) async {
        for _ in 0..<100 {
            if done() { return }
            await Task.yield()
        }
    }
}
