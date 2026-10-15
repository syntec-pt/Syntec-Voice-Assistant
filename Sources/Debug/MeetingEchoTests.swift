import Foundation

@MainActor
enum MeetingEchoTests {
    static func run(folder: URL) async -> Bool {
        var ok = true
        func check(_ value: Bool, _ title: String) { print("\(value ? "OK" : "FALHA") \(title)"); ok = ok && value }
        func item(_ text: String, _ source: MeetingSource, start: Double = 0.1, end: Double = 38.9) -> MeetingTranscriptItem {
            MeetingTranscriptItem(id: source == .microphone ? 1 : 2, source: source, start: start, end: end, text: text)
        }
        // Exemplo sintético. O par real só pode ser acrescentado quando a fonte estiver disponível.
        let mic = item("O orçamento da campanha é de 120 euros. Enviamos a proposta amanhã!", .microphone)
        let system = item("O ORÇAMENTO da campanha é de 120 euros, enviamos a proposta amanhã.", .system)
        check(MeetingEcho.isEcho(mic: mic, system: system), "eco normaliza maiúsculas e pontuação")
        // Par real da reunião de 15/10 às 18:03 (vídeo nas colunas do Mac), blocos de 0,1 a 38,9 s e 0,2 a 40,2 s.
        let realMic = item("Ouvinte da audiência, boa noite. Bem-vindo a mais uma entrevista no seu programa Papo Reto. O convidado tá passando, estamos em direto senhor. Já já está aqui a desrespeitar o o alinhamento da da da rádio, pronto. Então, é o convidado que temos hoje. Hoje vamos ter trabalho hoje, infelizmente. Quer dizer, esperou mesmo a entrevista estar no ar pra passar na na na câmara esse dia a casa de banho, mas pronto, se eu continuo aqui sabe muito bem. Pronto. Dá sua já boa noite aí à audiência, pra saberem que é você.", .microphone)
        let realSystem = item("Ouvinte, audiência, boa noite, bem-vindo a mais uma entrevista no seu programa Papo Reto, o convidado tá passando, estamos em direto senhor, já já está aqui a desrespeitar o o alinhamento da da da rádio, pronto. Então, é o convidado que temos hoje, hoje vamos ter trabalho hoje, infelizmente. Quer dizer, esperou mesmo a entrevista estar no ar pra passar na na câmara, decidir a casa de banho, mas pronto, se eu continuo, aqui sabe muito bem, pronto, dá só já boa noite aí a audiência, pra saberem que é você.", .system, start: 0.2, end: 40.2)
        check(MeetingEcho.isEcho(mic: realMic, system: realSystem), "eco real das colunas (reunião de 15/10) é detetado")
        let realLater = item("Boa noite, pessoal. Não, ainda não. Você vai tragar o meu trabalho, mas deixa uma boa noite. Prontos. O meu convidado de hoje é aquele que vocês já sabem quem segue a dinâmica das nossas redes sociais, já sabem de quem se trata.", .system, start: 0.2, end: 40.2)
        check(!MeetingEcho.isEcho(mic: realMic, system: realLater), "frases diferentes da mesma reunião não são eco")
        check(!MeetingEcho.isEcho(mic: item("Confirmo a entrega sexta-feira.", .microphone), system: system), "frases diferentes não são eco")
        check(!MeetingEcho.isEcho(mic: item("", .microphone), system: system)
            && !MeetingEcho.isEcho(mic: mic, system: item("", .system)), "texto vazio em qualquer fonte não é eco")
        check(!MeetingEcho.isEcho(mic: item("...", .microphone), system: system), "pontuação não é eco")
        check(!MeetingEcho.isEcho(mic: mic, system: item(system.text, .system, start: 38.9, end: 60)), "texto igual fora do intervalo não é eco")
        check(!MeetingEcho.isEcho(mic: item(system.text, .microphone, start: 0, end: 20),
                                  system: item(system.text, .system, start: 10, end: 30)), "50 por cento exatos de sobreposição não são eco")
        check(!MeetingEcho.isEcho(mic: item(system.text, .microphone, start: 1, end: 1), system: system), "duração nula não é eco")
        check(MeetingEcho.isEcho(mic: item("dois três quatro cinco seis", .microphone),
                                 system: item("dois três quatro cinco sete", .system)), "80 por cento das palavras do microfone são eco")
        check(!MeetingEcho.isEcho(mic: item("dois três quatro cinco seis", .microphone),
                                  system: item("dois três sete oito nove", .system)), "40 por cento de palavras em comum não são eco")
        for first in [MeetingSource.microphone, .system] {
            do {
                let store = MeetingStore(inMemory: true)
                var dependencies = MeetingDependencies()
                dependencies.liveTranscription = { false }; dependencies.liveRepliesEnabled = { false }
                dependencies.startIssue = { nil }
                dependencies.capture = { _ in MeetingFakeCapture(start: {}, stop: {}) }
                dependencies.transcribe = { samples, _, _ in samples[0] < 0.15 ? mic.text : system.text }
                let controller = MeetingController(store: store, folder: folder, dependencies: dependencies, observeSystem: false)
                await controller.start()
                guard let meeting = controller.current else { return false }
                func send(_ source: MeetingSource) throws -> MeetingSegment {
                    let name = MeetingAudioName.make(meetingID: meeting.id, source: source, start: 0.1, end: 38.9)
                    try AudioUtils.wavData([Float](repeating: source == .microphone ? 0.1 : 0.2, count: 32_000))
                        .write(to: folder.appendingPathComponent(name))
                    controller.receive(MeetingAudioBlock(source: source, start: 0.1, end: 38.9, filename: name), meeting: meeting)
                    return try store.segments(meeting.id).first { $0.audioFile == name }!
                }
                let a = try send(first)
                await settle { a.status == "done" }
                check(a.status == "done" && !a.text.isEmpty, "primeira fonte fica pronta antes da outra: \(first.label)")
                let b = try send(first == .microphone ? .system : .microphone)
                await settle { b.status == "done" }
                let parts = try store.segments(meeting.id)
                let own = parts.first { $0.source == "microphone" }!
                let other = parts.first { $0.source == "system" }!
                check(own.status == "done" && own.text.isEmpty && own.failure == "eco das colunas"
                      && other.status == "done" && other.text == system.text, "eco removido com primeira fonte \(first.label)")
                let summary = try MeetingPrompts.user(notes: "", segments: parts.filter { $0.status == "done" && !$0.text.isEmpty }.map(\.item))
                let data = try JSONSerialization.jsonObject(with: Data(summary.utf8)) as! [String: Any]
                let rows = data["segmentos"] as! [[String: Any]]
                check(rows.count == 1 && rows[0]["fonte"] as? String == "Outros", "resumo só inclui Outros após remover eco")
                await controller.pause()
            } catch { check(false, "integração de eco: \(error)") }
        }
        return ok
    }
    private static func settle(_ done: () -> Bool) async {
        for _ in 0..<500 {
            if done() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}
