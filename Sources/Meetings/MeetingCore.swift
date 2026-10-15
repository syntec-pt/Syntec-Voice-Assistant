import Foundation

enum MeetingSource: String, CaseIterable, Codable {
    case microphone, system
    var label: String { self == .microphone ? "Eu" : "Outros" }
}

enum MeetingState: String {
    case idle, recording, paused, resuming, finalizing, ready, interrupted
    var label: String {
        switch self {
        case .idle: return "Sem reunião"
        case .recording: return "A gravar"
        case .paused: return "Em pausa"
        case .resuming: return "A retomar"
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
    private var firstBlock: Bool
    private var silenceEligibleAt = 0
    init(rate: Int = 16_000, firstBlock: Bool = false) { self.rate = rate; self.firstBlock = firstBlock }

    mutating func append(_ samples: [Float], allowsSilenceCut: Bool = true) -> [Piece] {
        var pieces: [Piece] = []
        if !allowsSilenceCut { silenceEligibleAt = consumed + pending.count + samples.count + max(1, rate / 5) }
        // Divide também entradas grandes: o limite não depende do tamanho da callback.
        for sample in samples {
            pending.append(sample)
            let count = pending.count
            guard count >= rate * (firstBlock ? 8 : 20) else { continue }
            let window = max(1, rate / 5)
            if count % window == 0 {
                let energy = pending.suffix(window).reduce(Float(0)) { $0 + $1 * $1 }
                if (allowsSilenceCut && consumed + count >= silenceEligibleAt && sqrt(energy / Float(window)) < 0.004) || count >= rate * (firstBlock ? 20 : 40) {
                    pieces.append(take())
                }
            }
        }
        return pieces
    }

    mutating func finish() -> Piece? { pending.isEmpty ? nil : take() }
    private mutating func take() -> Piece {
        let piece = Piece(start: consumed, samples: pending)
        firstBlock = false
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

/// Critério acústico, independente do texto que o fornecedor possa inventar.
enum MeetingVoice {
    static let rmsThreshold: Float = 0.01
    static let minimumSeconds = 0.5
    static func seconds(_ samples: [Float], rate: Int = 16_000) -> Double {
        let window = max(1, rate / 50) // 20 ms, incluindo a última janela incompleta.
        var voiced = 0
        for start in stride(from: 0, to: samples.count, by: window) {
            let slice = samples[start..<min(start + window, samples.count)]
            let energy = slice.reduce(Float(0)) { $0 + $1 * $1 }
            if sqrt(energy / Float(slice.count)) > rmsThreshold { voiced += slice.count }
        }
        return Double(voiced) / Double(rate)
    }
}

/// Tempos relativos recuperáveis sem abrir o áudio nem consultar estado em memória.
enum MeetingAudioName {
    struct Metadata {
        let meetingID: UUID
        let source: MeetingSource
        let start: Double
        let end: Double
    }
    static func make(meetingID: UUID, source: MeetingSource, start: Double, end: Double) -> String {
        "reuniao_\(meetingID.uuidString)_\(source.rawValue)_\(Int((start * 1000).rounded()))_\(Int((end * 1000).rounded()))_\(UUID().uuidString).wav"
    }
    static func parse(_ filename: String) -> Metadata? {
        guard filename.hasSuffix(".wav") else { return nil }
        let parts = filename.dropLast(4).split(separator: "_")
        guard parts.count == 6, parts[0] == "reuniao", let id = UUID(uuidString: String(parts[1])),
              let source = MeetingSource(rawValue: String(parts[2])), let a = Int(parts[3]),
              let b = Int(parts[4]), a >= 0, b >= a, UUID(uuidString: String(parts[5])) != nil else { return nil }
        return Metadata(meetingID: id, source: source, start: Double(a) / 1000, end: Double(b) / 1000)
    }
}

/// Compara só fontes distintas com mais de metade do bloco mais curto em comum no tempo.
enum MeetingEcho {
    static let minimumMicrophoneFraction = 0.8
    static func fraction(mic: MeetingTranscriptItem, system: MeetingTranscriptItem) -> Double? {
        guard mic.source == .microphone, system.source == .system else { return nil }
        let duration = min(mic.end - mic.start, system.end - system.start)
        let overlap = min(mic.end, system.end) - max(mic.start, system.start)
        guard duration > 0, overlap > duration * 0.5 else { return nil }
        let a = words(mic.text), b = words(system.text)
        guard a.count >= 3, !b.isEmpty else { return nil }
        return Double(a.intersection(b).count) / Double(a.count)
    }
    static func isEcho(mic: MeetingTranscriptItem, system: MeetingTranscriptItem) -> Bool {
        (fraction(mic: mic, system: system) ?? 0) >= minimumMicrophoneFraction
    }
    private static func words(_ text: String) -> Set<String> {
        let fillers: Set<String> = ["uh", "ah", "eh", "hum", "tipo", "ya"]
        return Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }
            .map(String.init).filter { $0.count > 2 && !fillers.contains($0) })
    }
}

enum MeetingLiveText {
    static func hasLetters(_ text: String) -> Bool { text.contains(where: \.isLetter) }
}

/// Política temporal partilhada pelo escritor e pelos ensaios sem hardware.
enum MeetingAudioTiming {
    enum Jump: Equatable { case none, pad(Int), ignore, restart }
    static func jump(_ seconds: Double) -> Jump {
        if seconds > 3 || seconds < -0.5 { return .restart }
        if seconds > 0 { return .pad(Int((seconds * 16_000).rounded())) }
        if seconds < 0 { return .ignore }
        return .none
    }
}
