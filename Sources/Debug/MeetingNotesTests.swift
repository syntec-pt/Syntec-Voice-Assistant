import Foundation

@MainActor
enum MeetingNotesTests {
    static func run() async -> Bool {
        var ok = true
        func check(_ value: Bool, _ name: String) { print("\(value ? "OK" : "FALHA") \(name)"); ok = ok && value }
        let store = MeetingStore(inMemory: true)
        let meeting = Meeting()
        meeting.state = MeetingState.ready.rawValue
        store.context.insert(meeting)
        let segment = MeetingSegment(meetingID: meeting.id, number: 1, source: .system, start: 0, end: 20, audioFile: "notas-teste.wav")
        segment.status = "done"; segment.text = "A entrega ficou combinada para sexta-feira por 120 euros."
        store.context.insert(segment)
        let human = MeetingHumanNotes(meetingID: meeting.id); human.text = "Prioridade: entrega"
        store.context.insert(human)
        var received: [(String, String)] = []
        var dependencies = MeetingDependencies()
        dependencies.liveTranscription = { false }; dependencies.liveRepliesEnabled = { false }
        dependencies.hideReply = {}
        dependencies.generateNotes = { system, user in
            received.append((system, user))
            return "Entrega na sexta-feira, 120 euros. [s1]"
        }
        let controller = MeetingController(store: store, dependencies: dependencies, observeSystem: false)
        do {
            for template in MeetingPrompts.Template.allCases {
                let previous = try store.generated(meeting.id).last?.text ?? ""
                let request = MeetingPrompts.Request(template: template, previous: previous, instruction: "Foca os prazos")
                await controller.finalizeSaved(meeting, request: request)
                for _ in 0..<100 {
                    if controller.state == .ready { break }
                    await Task.yield()
                }
                let saved = try store.generated(meeting.id)
                check(controller.state == .ready && saved.contains { $0.templateID == template.rawValue }, "controlador guarda modelo \(template.name)")
                guard let call = received.last else { check(false, "pedido de notas em falta"); return false }
                let json = try JSONSerialization.jsonObject(with: Data(call.1.utf8)) as! [String: Any]
                check(call.0 == MeetingPrompts.system(for: template) && json["modelo"] as? String == template.rawValue
                    && json["pedido_da_pessoa"] as? String == request.instruction
                    && json["versao_anterior"] as? String == previous, "controlador envia variação e contexto como dados")
            }
            check(try store.generated(meeting.id).count == 6, "seis versões preservadas na loja")
            check(try store.notes(meeting.id)?.text == human.text && store.segments(meeting.id).first?.text == segment.text,
                  "gerar variações preserva notas humanas e transcrição")
        } catch { check(false, "notas: \(error)") }
        return ok
    }
}
