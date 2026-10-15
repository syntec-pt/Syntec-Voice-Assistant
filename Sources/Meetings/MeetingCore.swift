import Foundation

enum MeetingSource: String, CaseIterable, Codable {
    case microphone, system
    var label: String { self == .microphone ? "Eu" : "Outros" }
}

enum MeetingState: String {
    case idle, recording, paused, finalizing, ready, interrupted
    var label: String {
        switch self {
        case .idle: return "Sem reunião"
        case .recording: return "A gravar"
        case .paused: return "Em pausa"
        case .finalizing: return "A finalizar"
        case .ready: return "Concluída"
        case .interrupted: return "Interrompida"
        }
    }
}

/// Apenas um bloco em memória por fonte. Fronteiras em amostras, sem sobreposição.
struct MeetingChunker {
    struct Piece {
        let start: Int
        let samples: [Float]
    }
    let rate: Int
    private(set) var pending: [Float] = []
    private(set) var consumed = 0
    init(rate: Int = 16_000) { self.rate = rate }

    mutating func append(_ samples: [Float]) -> [Piece] {
        var pieces: [Piece] = []
        // Divide também entradas grandes: o limite não depende do tamanho da callback.
        for sample in samples {
            pending.append(sample)
            let count = pending.count
            guard count >= rate * 10 else { continue }
            let window = max(1, rate / 5)
            if count % window == 0 {
                let energy = pending.suffix(window).reduce(Float(0)) { $0 + $1 * $1 }
                if sqrt(energy / Float(window)) < 0.004 || count >= rate * 25 {
                    pieces.append(take())
                }
            }
        }
        return pieces
    }

    mutating func finish() -> Piece? { pending.isEmpty ? nil : take() }
    private mutating func take() -> Piece {
        let piece = Piece(start: consumed, samples: pending)
        consumed += pending.count
        pending = []
        return piece
    }
}

struct MeetingTranscriptItem: Identifiable {
    let id: Int
    let source: MeetingSource
    let start: Double
    let end: Double
    let text: String
}

enum MeetingTimeline {
    static func ordered(_ items: [MeetingTranscriptItem]) -> [MeetingTranscriptItem] {
        items.sorted { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start }
    }
    static func time(_ seconds: Double) -> String {
        let n = max(0, Int(seconds))
        return String(format: "%02d:%02d", n / 60, n % 60)
    }
}
