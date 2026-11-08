import AVFoundation
import Foundation
import Speech

/// Texto ao vivo do ditado no próprio Mac. Só alimenta a pílula.
final class LiveTranscriber: @unchecked Sendable {
    private let queue = DispatchQueue(label: "agency.syntec.dictation.live")
    private let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var analyzer: SpeechAnalyzer?
    private var converter: AVAudioConverter?
    private var target: AVAudioFormat?
    private var results: Task<Void, Never>?
    private let onPartial: (String) -> Void
    private let onFinal: (String) -> Void

    /// Resultados rápidos: palavras a cada segundo. Sem isto, num ditado curto nada chega antes do fim (medido a 30/10: 1.º texto aos 8,8 s).
    init(onPartial: @escaping (String) -> Void, onFinal: @escaping (String) -> Void) {
        self.onPartial = onPartial; self.onFinal = onFinal
    }

    static func locale(for language: DictationLanguage) -> Locale {
        Locale(identifier: language == .en ? "en_US" : "pt_PT")
    }

    /// Prepara o modelo do idioma (descarrega-o na primeira vez) e abre a sessão.
    func start(locale: Locale) async throws {
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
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
                    guard LiveText.hasLetters(text) else { continue }
                    if result.isFinal {
                        self.onFinal(text)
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

    /// Recebe PCM a 16 kHz mono da thread de áudio. Antes de a sessão abrir, o áudio é ignorado.
    func feed(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        queue.async {
            guard let continuation = self.continuation, let converter = self.converter, let target = self.target,
                  let input = AVAudioPCMBuffer(pcmFormat: self.source, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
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

enum LiveText {
    static func hasLetters(_ text: String) -> Bool { text.contains(where: \.isLetter) }
}
