import Foundation
import SwiftData

/// Loja independente: acrescenta reuniões sem migrar nem alterar a loja dos ditados.
@MainActor
final class MeetingStore {
    static let shared = MeetingStore()
    let container: ModelContainer
    var context: ModelContext { container.mainContext }
    init(inMemory: Bool = false, url: URL? = nil) {
        let config = inMemory ? ModelConfiguration(isStoredInMemoryOnly: true) :
            ModelConfiguration(url: url ?? AppPaths.support.appendingPathComponent("reunioes.store"))
        do {
            container = try ModelContainer(for: Meeting.self, MeetingSegment.self, MeetingHumanNotes.self,
                                           MeetingGeneratedNotes.self, MeetingGap.self, configurations: config)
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
    func gaps(_ id: UUID) throws -> [MeetingGap] {
        try context.fetch(FetchDescriptor<MeetingGap>(predicate: #Predicate { $0.meetingID == id },
                                                     sortBy: [SortDescriptor(\MeetingGap.start)]))
    }
    func allSegments() throws -> [MeetingSegment] { try context.fetch(FetchDescriptor<MeetingSegment>()) }

    @discardableResult
    func index(_ block: MeetingAudioBlock, meetingID: UUID) throws -> MeetingSegment {
        let existing = try allSegments()
        if let same = existing.first(where: { $0.audioFile == block.filename }) { return same }
        let next = (existing.filter { $0.meetingID == meetingID }.map(\.number).max() ?? 0) + 1
        let segment = MeetingSegment(meetingID: meetingID, number: next, source: block.source,
            start: block.start, end: block.end, audioFile: block.filename)
        context.insert(segment)
        try save()
        return segment
    }

    /// Não infere tempos dos nomes antigos: preserva-os em disco até haver prova no índice.
    @discardableResult
    func recover(folder: URL? = nil, now: Date = .now) throws -> Set<UUID> {
        var recovered = Set<UUID>()
        let meetings = try meetings()
        for meeting in meetings where ["recording", "paused", "finalizing", "resuming"].contains(meeting.state) {
            meeting.state = MeetingState.interrupted.rawValue
            meeting.issue = "Recuperada: a transcrever os blocos guardados."
            meeting.endedAt = meeting.endedAt ?? now
            recovered.insert(meeting.id)
            for segment in try segments(meeting.id) where segment.status == "processing" { segment.status = "pending" }
            for gap in try gaps(meeting.id) where gap.end == nil {
                gap.end = max(gap.start, now.timeIntervalSince(meeting.startedAt))
            }
        }
        if let folder {
            for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                guard let metadata = MeetingAudioName.parse(file.lastPathComponent),
                      meetings.contains(where: { $0.id == metadata.meetingID }) else { continue }
                let before = try allSegments().contains { $0.audioFile == file.lastPathComponent }
                if !before {
                    try index(MeetingAudioBlock(source: metadata.source, start: metadata.start,
                        end: metadata.end, filename: file.lastPathComponent), meetingID: metadata.meetingID)
                    recovered.insert(metadata.meetingID)
                }
            }
        }
        // Uma recuperação anterior pode ter sido interrompida durante a transcrição.
        for segment in try allSegments() where ["pending", "processing"].contains(segment.status) {
            segment.status = "pending"; recovered.insert(segment.meetingID)
        }
        try save()
        return recovered
    }
}
