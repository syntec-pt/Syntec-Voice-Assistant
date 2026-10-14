import Foundation
import WhisperKit

/// Transcrição 100% local com o WhisperKit (Core ML, Apple Silicon).
@MainActor
final class LocalWhisper: ObservableObject {
    static let shared = LocalWhisper()

    enum State: Equatable { case notLoaded, downloading(Double), loading, ready, failed(String) }
    @Published private(set) var state: State = .notLoaded
    private var pipe: WhisperKit?
    private var loadedModel: String?
    private var loadTask: Task<Void, Never>?

    func isDownloaded(_ model: LocalWhisperModel) -> Bool {
        let folder = AppPaths.models.appendingPathComponent("models/argmaxinc/whisperkit-coreml/\(model.rawValue)")
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent("AudioEncoder.mlmodelc").path)
    }

    /// Manda o modelo para o Lixo (recuperável) e liberta-o da memória.
    func remove(_ model: LocalWhisperModel) {
        let folder = AppPaths.models.appendingPathComponent("models/argmaxinc/whisperkit-coreml/\(model.rawValue)")
        try? FileManager.default.trashItem(at: folder, resultingItemURL: nil)
        if loadedModel == model.rawValue { pipe = nil; loadedModel = nil }
        state = .notLoaded
    }

    /// Descarrega (se preciso) e carrega o modelo. Seguro para chamar várias vezes.
    func prepare(_ model: LocalWhisperModel) async {
        if loadedModel == model.rawValue, pipe != nil { state = .ready; return }
        if let loadTask { await loadTask.value; if loadedModel == model.rawValue { return } }
        let task = Task { @MainActor in
            do {
                state = .downloading(0)
                let folder = try await WhisperKit.download(variant: model.rawValue, downloadBase: AppPaths.models) { p in
                    Task { @MainActor in LocalWhisper.shared.state = .downloading(p.fractionCompleted) }
                }
                state = .loading
                let config = WhisperKitConfig(model: model.rawValue, downloadBase: AppPaths.models, modelFolder: folder.path,
                                              verbose: false, logLevel: .error, prewarm: true, load: true, download: false)
                let p = try await WhisperKit(config)
                pipe = p
                loadedModel = model.rawValue
                state = .ready
            } catch {
                state = .failed(error.localizedDescription)
            }
        }
        loadTask = task
        await task.value
        loadTask = nil
    }

    func transcribe(samples: [Float], language: DictationLanguage, vocabulary: [String]) async throws -> String {
        if pipe == nil || loadedModel != Settings.shared.localModel.rawValue {
            await prepare(Settings.shared.localModel)
        }
        guard let pipe else {
            if case .failed(let m) = state { throw EngineError("Modelo local indisponível: \(m)") }
            throw EngineError("Modelo local ainda não está carregado.")
        }
        var promptTokens: [Int]? = nil
        if !vocabulary.isEmpty, let tok = pipe.tokenizer {
            let prompt = " " + vocabulary.prefix(40).joined(separator: ", ") + "."
            let ids = tok.encode(text: prompt).filter { $0 < tok.specialTokens.specialTokenBegin }
            if !ids.isEmpty { promptTokens = Array(ids.suffix(120)) }
        }
        let opts = DecodingOptions(
            verbose: false, task: .transcribe, language: language.whisperCode, temperature: 0,
            usePrefillPrompt: language.whisperCode != nil, detectLanguage: language.whisperCode == nil,
            skipSpecialTokens: true, withoutTimestamps: true, promptTokens: promptTokens,
            chunkingStrategy: AudioUtils.duration(samples) > 28 ? .vad : ChunkingStrategy.none
        )
        let results = await pipe.transcribe(audioArrays: [samples], decodeOptions: opts)
        guard let r = results.first, let segments = r else { throw EngineError("A transcrição local falhou.") }
        return segments.map(\.text).joined(separator: " ")
    }
}

struct WhisperKitEngine: TranscriptionEngine {
    var name: String { "Whisper local (\(Settings.shared.localModel == .turbo ? "turbo" : "small"))" }
    func transcribe(samples: [Float], language: DictationLanguage, vocabulary: [String]) async throws -> String {
        try await LocalWhisper.shared.transcribe(samples: samples, language: language, vocabulary: vocabulary)
    }
}
