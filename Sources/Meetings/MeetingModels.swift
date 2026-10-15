import Foundation
import SwiftData

@Model final class Meeting {
    var id: UUID
    var title: String
    var startedAt: Date
    var endedAt: Date?
    var state: String
    var issue: String
    init() {
        id = UUID(); title = "Reunião"; startedAt = .now; state = MeetingState.idle.rawValue; issue = ""
    }
}

@Model final class MeetingSegment {
    var meetingID: UUID
    var number: Int
    var source: String
    var start: Double
    var end: Double
    var audioFile: String
    var text: String
    var status: String
    var attempts: Int
    var failure: String
    init(meetingID: UUID, number: Int, source: MeetingSource, start: Double, end: Double, audioFile: String) {
        self.meetingID = meetingID; self.number = number; self.source = source.rawValue
        self.start = start; self.end = end; self.audioFile = audioFile
        text = ""; status = "pending"; attempts = 0; failure = ""
    }
    var item: MeetingTranscriptItem {
        MeetingTranscriptItem(id: number, source: MeetingSource(rawValue: source) ?? .microphone,
                              start: start, end: end, text: text)
    }
}

@Model final class MeetingHumanNotes {
    var meetingID: UUID
    var text: String
    var updatedAt: Date
    init(meetingID: UUID) { self.meetingID = meetingID; text = ""; updatedAt = .now }
}

@Model final class MeetingGeneratedNotes {
    var meetingID: UUID
    var text: String
    var promptVersion: String
    var templateID: String? = nil
    var createdAt: Date
    var costUSD: Double
    var seconds: Double
    init(meetingID: UUID, text: String, costUSD: Double, seconds: Double, templateID: String? = nil) {
        self.meetingID = meetingID; self.text = text; self.costUSD = costUSD; self.seconds = seconds
        self.templateID = templateID
        promptVersion = MeetingPrompts.version; createdAt = .now
    }
}

/// Entidade adicional. Os quatro modelos existentes conservam o esquema da fase 1.
@Model final class MeetingGap {
    var meetingID: UUID
    var source: String
    var start: Double
    var end: Double?
    var reason: String
    init(meetingID: UUID, source: String, start: Double, end: Double? = nil, reason: String) {
        self.meetingID = meetingID; self.source = source; self.start = start
        self.end = end; self.reason = reason
    }
}
