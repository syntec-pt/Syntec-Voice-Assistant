import Foundation

@MainActor
enum MeetingStoreTests {
    static func run() -> Bool {
        do {
            let store = MeetingStore(inMemory: true)
            let meeting = Meeting()
            meeting.state = MeetingState.recording.rawValue
            let human = MeetingHumanNotes(meetingID: meeting.id)
            human.text = "Nota escrita pela pessoa"
            let segment = MeetingSegment(meetingID: meeting.id, number: 12, source: .system,
                start: 20, end: 30, audioFile: "teste.wav")
            segment.status = "processing"
            store.context.insert(meeting); store.context.insert(human); store.context.insert(segment)
            store.context.insert(MeetingGeneratedNotes(meetingID: meeting.id, text: "Versão um", costUSD: 0.01, seconds: 1))
            store.context.insert(MeetingGeneratedNotes(meetingID: meeting.id, text: "Versão dois", costUSD: 0.02, seconds: 2, templateID: MeetingPrompts.Template.short.rawValue))
            try store.save()
            try store.recover()
            let restored = try store.meetings()
            let parts = try store.segments(meeting.id)
            let versions = try store.generated(meeting.id)
            let preservedNotes = try store.notes(meeting.id)?.text
            let ok = restored.count == 1 && restored.first?.state == MeetingState.interrupted.rawValue
                && parts.count == 1 && parts.first?.status == "pending" && parts.first?.number == 12
                && preservedNotes == human.text
                && versions.contains { $0.text == "Versão um" && $0.templateID == nil }
                && versions.contains { $0.text == "Versão dois" && $0.templateID == "resumo-curto" }
                && versions.count == 2 && versions.allSatisfy { $0.promptVersion == MeetingPrompts.version }
            print("\(ok ? "OK" : "FALHA") SwiftData: recuperação, notas humanas preservadas e duas versões do resumo")
            return ok
        } catch {
            print("FALHA SwiftData de reuniões: \(error)")
            return false
        }
    }
}
