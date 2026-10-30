import AVFoundation
import Foundation
import Speech

/// Transcrição em contínuo do som do Mac, no próprio Mac (SpeechTranscriber). Só mostra e mede o atraso:
/// a transcrição guardada da reunião continua a ser a do Grok por blocos.
final class MeetingLiveTranscriber: @unchecked Sendable {
    struct Final {
        let text: String
        let audioEnd: Double
        let delay: Double
    }
    private let queue = DispatchQueue(label: "agency.syntec.meeting.live")
    private let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var analyzer: SpeechAnalyzer?
    private var converter: AVAudioConverter?
    private var target: AVAudioFormat?
    private var origin: Double?
    private var results: Task<Void, Never>?
    private let onPartial: (String) -> Void
    private let onFinal: (Final) -> Void
    private let fast: Bool

    /// `fast`: palavras a cada segundo. Sem isto, num ditado curto nada chega antes do fim (medido a 30/10: 1.º texto aos 8,8 s).
    init(fast: Bool = false, onPartial: @escaping (String) -> Void, onFinal: @escaping (Final) -> Void) {
        self.fast = fast; self.onPartial = onPartial; self.onFinal = onFinal
    }

    static func locale(for language: DictationLanguage) -> Locale {
        Locale(identifier: language == .en ? "en_US" : "pt_PT")
    }

    /// Prepara o modelo do idioma (descarrega-o na primeira vez) e abre a sessão.
    func start(locale: Locale) async throws {
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                            reportingOptions: fast ? [.volatileResults, .fastResults] : [.volatileResults], attributeOptions: [.audioTimeRange])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
              let converter = AVAudioConverter(from: source, to: format) else {
            throw EngineError("O reconhecimento no Mac não aceita este formato de áudio.")
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        try await analyzer.start(inputSequence: stream)
        results = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    guard let self else { return }
                    let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard MeetingLiveText.hasLetters(text) else { continue }
                    if result.isFinal {
                        let end = result.range.end.seconds
                        let origin = self.queue.sync { self.origin } ?? ProcessInfo.processInfo.systemUptime
                        let delay = ProcessInfo.processInfo.systemUptime - origin - end
                        self.onFinal(Final(text: text, audioEnd: end, delay: delay))
                    } else {
                        self.onPartial(text)
                    }
                }
            } catch { DiagLog.write("ao vivo: os resultados pararam: \(error.localizedDescription)") }
        }
        queue.sync {
            self.analyzer = analyzer; self.continuation = continuation
            self.converter = converter; self.target = format
        }
    }

    /// Chamado na fila do escritor com PCM a 16 kHz mono. Antes de a sessão abrir, o áudio é ignorado.
    func feed(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        queue.async {
            guard let continuation = self.continuation, let converter = self.converter, let target = self.target,
                  let input = AVAudioPCMBuffer(pcmFormat: self.source, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
            // O relógio da sessão conta só o áudio entregue: o atraso mede-se contra o primeiro bloco.
            if self.origin == nil { self.origin = ProcessInfo.processInfo.systemUptime - Double(samples.count) / 16_000 }
            input.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
            let capacity = AVAudioFrameCount(Double(samples.count) * target.sampleRate / 16_000) + 32
            guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var given = false
            var error: NSError?
            converter.convert(to: output, error: &error) { _, status in
                if given { status.pointee = .noDataNow; return nil }
                given = true; status.pointee = .haveData; return input
            }
            if error == nil, output.frameLength > 0 { continuation.yield(AnalyzerInput(buffer: output)) }
        }
    }

    func stop() async {
        let (analyzer, continuation) = queue.sync { () -> (SpeechAnalyzer?, AsyncStream<AnalyzerInput>.Continuation?) in
            defer { self.continuation = nil; self.analyzer = nil }
            return (self.analyzer, self.continuation)
        }
        continuation?.finish()
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        _ = await results?.value
        results = nil
    }
}

/// Atrasos das frases fechadas numa reunião, para o resumo no registo.
enum MeetingLiveStats {
    static func percentile(_ values: [Double], _ p: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let rank = Int((p * Double(sorted.count - 1)).rounded())
        return sorted[min(max(rank, 0), sorted.count - 1)]
    }
    static func summary(_ delays: [Double]) -> String {
        guard let p50 = percentile(delays, 0.5), let p95 = percentile(delays, 0.95) else { return "ao vivo: sem frases fechadas" }
        return String(format: "ao vivo: %d frases, atraso mediano %.2fs, p95 %.2fs, máximo %.2fs",
                      delays.count, p50, p95, delays.max() ?? 0)
    }
}
