import Foundation
import SwiftData

/// Loja independente: acrescenta reuniões sem migrar nem alterar a loja dos ditados.
@MainActor
final class MeetingStore {
    static let shared = MeetingStore()
    let container: ModelContainer
    var context: ModelContext { container.mainContext }
    init(inMemory: Bool = false) {
        let config = inMemory ? ModelConfiguration(isStoredInMemoryOnly: true) :
            ModelConfiguration(url: AppPaths.support.appendingPathComponent("reunioes.store"))
        do {
            container = try ModelContainer(for: Meeting.self, MeetingSegment.self, MeetingHumanNotes.self,
                                           MeetingGeneratedNotes.self, configurations: config)
        } catch { fatalError("Não foi possível abrir as reuniões: \(error)") }
    }
    func save() throws { try context.save() }
    func meetings() throws -> [Meeting] {
        try context.fetch(FetchDescriptor<Meeting>(sortBy: [SortDescriptor(\Meeting.startedAt, order: .reverse)]))
    }
    func segments(_ id: UUID) throws -> [MeetingSegment] {
        try context.fetch(FetchDescriptor<MeetingSegment>(predicate: #Predicate { $0.meetingID == id },
                                                         sortBy: [SortDescriptor(\MeetingSegment.start), SortDescriptor(\MeetingSegment.number)]))
    }
    func notes(_ id: UUID) throws -> MeetingHumanNotes? {
        try context.fetch(FetchDescriptor<MeetingHumanNotes>(predicate: #Predicate { $0.meetingID == id })).first
    }
    func generated(_ id: UUID) throws -> [MeetingGeneratedNotes] {
        try context.fetch(FetchDescriptor<MeetingGeneratedNotes>(predicate: #Predicate { $0.meetingID == id },
                                                               sortBy: [SortDescriptor(\MeetingGeneratedNotes.createdAt, order: .reverse)]))
    }
    func recover() throws {
        for meeting in try meetings() where ["recording", "paused", "finalizing"].contains(meeting.state) {
            meeting.state = MeetingState.interrupted.rawValue
            meeting.issue = "A app fechou durante a reunião. O áudio dos blocos guardados pode ser transcrito novamente."
            for segment in try segments(meeting.id) where segment.status == "processing" { segment.status = "pending" }
        }
        try save()
    }
}
