import AppKit
import AVFoundation

@MainActor
final class DictationController: ObservableObject, HotkeyDelegate {
    static let shared = DictationController()

    enum Phase: Equatable {
        case idle
        case recording(DictationMode)
        case processing(DictationMode)
        case done(String)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published var level: Float = 0
    @Published private(set) var lastResult: String = ""
    @Published private(set) var lastTimings: String = ""
    /// O que já se ouviu, transcrito no Mac enquanto se fala. Só se mostra na barra; o texto colado continua a vir da transcrição normal.
    @Published private(set) var liveText = ""

    let hotkeys = HotkeyMonitor()
    private let recorder: any DictationRecording
    private let meetingAudio: DictationMeetingAudio
    private let showOverlay: @MainActor () -> Void
    private let hideOverlay: @MainActor () -> Void
    private var context: DictationContext?
    private var contextTask: Task<DictationContext, Never>?
    private var recordStart = Date()
    private var captureID: UUID?
    private var captureTask: Task<Void, Never>?
    private var sampleWatchdog: Task<Void, Never>?
    private var mode: DictationMode = .pushToTalk
    private var resetTask: Task<Void, Never>?
    private var pipelineTask: Task<Void, Never>?
    /// Áudio do último ditado que falhou, para "Tentar outra vez" sem voltar a falar.
    private(set) var failedAudio: (samples: [Float], mode: DictationMode, seconds: Double, file: String)?
    var canRetry: Bool { failedAudio != nil }
    // Transcrição por pedaços enquanto a pessoa fala.
    private var chunkTimer: Timer?
    private var chunkStart = 0
    private var chunkTasks: [Task<String, Error>] = []
    private var chunkFailed = false
    private var chunkVocabulary: [String] = []
    private let liveFeed = LiveFeed()
    private var liveFinals: [String] = []

    var isBusy: Bool { if case .processing = phase { return true }; return false }

    init(recorder: any DictationRecording = AudioRecorder(), meetingAudio: DictationMeetingAudio? = nil,
         showOverlay: @escaping @MainActor () -> Void = { OverlayController.shared.show() },
         hideOverlay: @escaping @MainActor () -> Void = { OverlayController.shared.hide() }) {
        self.recorder = recorder; self.meetingAudio = meetingAudio ?? DictationMeetingAudio()
        self.showOverlay = showOverlay; self.hideOverlay = hideOverlay
        hotkeys.delegate = self
        recorder.onLevel = { [weak self] l in
            Task { @MainActor in self?.level = l }
        }
        recorder.onSamples = { [liveFeed] samples in liveFeed.feed(samples) }
    }

    func setPhaseForSnapshot(_ p: Phase) { phase = p }

    // MARK: HotkeyDelegate

    func hotkeyBegin(mode: DictationMode) {
        // Ditado iniciado pela barra: o atalho serve para o terminar.
        if case .recording = phase { finish(); return }
        begin(mode: mode)
    }
    func hotkeySwitch(to mode: DictationMode) {
        self.mode = mode
        if case .recording = phase { phase = .recording(mode) }
    }
    func hotkeyEnd() { finish() }
    func hotkeyCancel() { cancel() }
    /// Esc por engano não pode deitar fora o ditado: termina e cola o que já foi ouvido. Para cancelar de vez,
    /// um segundo Esc durante o processamento. No modo comando, cancela logo (não executa um comando por engano).
    func hotkeyEscape() {
        if case .recording(let current) = phase, current != .command {
            DiagLog.write("ditado: Esc a meio, a colar o que foi ouvido")
            finish()
        } else {
            cancel()
        }
    }

    // MARK: Ciclo

    func begin(mode: DictationMode) {
        DiagLog.write("ditado: início (\(mode.rawValue))")
        guard !isBusy else { DiagLog.write("ditado: ignorado, ainda a processar o anterior"); return }
        if case .recording = phase { return }
        resetTask?.cancel()
        CorrectionLearner.shared.finish()
        self.mode = mode
        let s = Settings.shared
        // O contexto lê-se no início: depois de colar, a caixa já teria mudado.
        contextTask = Task.detached(priority: .userInitiated) {
            ContextReader.capture(readText: s.useScreenContext, enhanceElectron: s.enhanceElectronAX)
        }
        meetingAudio.begin()
        let id = UUID(); captureID = id
        phase = .recording(mode)
        showOverlay()
        captureTask = Task {
            guard self.captureID == id else { return }
            do {
                try await recorder.start()
                guard self.captureID == id else { return }
                startChunking()
                startLive(id: id)
                watchSamples(id: id, retry: true)
            } catch {
                guard self.captureID == id else { return }
                captureID = nil
                stopLive()
                _ = recorder.stop()
                fail("Microfone: \(error.localizedDescription)")
                hotkeys.reset()
            }
        }
        recordStart = Date()
        CostMeter.shared.reset()
        if (mode == .command ? s.commandProvider : s.cleanup) == .appleLocal { AppleLocalProcessor.prewarm() }
        Sounds.play(.start)
        // Silencia depois do som de início, para ele ainda se ouvir.
        if s.muteWhileDictating { DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { if self.captureID == id { self.meetingAudio.muteIfAllowed() } } }
    }

    private func watchSamples(id: UUID, retry: Bool) {
        sampleWatchdog?.cancel()
        sampleWatchdog = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, captureID == id, recorder.sampleCount == 0 else { return }
            if retry {
                DiagLog.write("ditado: zero amostras após 2 s, a reiniciar o motor uma vez")
                _ = recorder.stop()
                do {
                    try await recorder.start()
                    guard captureID == id else { return }
                    watchSamples(id: id, retry: false)
                    return
                } catch {
                    guard captureID == id else { return }
                    DiagLog.write("ditado: reinício falhou: \(error.localizedDescription)")
                }
            }
            guard captureID == id else { return }
            captureID = nil
            stopLive()
            stopChunking(discard: true); _ = recorder.stop()
            hotkeys.reset()
            fail("O microfone não está a enviar som. Tenta outra vez.")
        }
    }

    private func closeCapture() {
        captureID = nil
        captureTask?.cancel(); captureTask = nil
        sampleWatchdog?.cancel(); sampleWatchdog = nil
        stopLive()
    }

    // MARK: Texto ao vivo

    /// Reconhecimento da Apple no próprio Mac, só para a barra. Se falhar, o ditado segue sem ele.
    private func startLive(id: UUID) {
        liveText = ""; liveFinals = []
        let session = MeetingLiveTranscriber(fast: true, onPartial: { [weak self] text in
            Task { @MainActor in
                guard let self, self.captureID == id else { return }
                self.liveText = (self.liveFinals + [text]).joined(separator: " ")
            }
        }, onFinal: { [weak self] final in
            Task { @MainActor in
                guard let self, self.captureID == id else { return }
                self.liveFinals.append(final.text)
                self.liveText = self.liveFinals.joined(separator: " ")
            }
        })
        liveFeed.replace(with: session)
        let locale = MeetingLiveTranscriber.locale(for: Settings.shared.language)
        let feed = liveFeed
        Task {
            do {
                try await session.start(locale: locale)
                // Ditado curto: terminou antes de a sessão abrir.
                if !feed.isCurrent(session) { await session.stop() } else { DiagLog.write("ditado ao vivo: a ouvir (\(locale.identifier))") }
            } catch { DiagLog.write("ditado ao vivo: não arrancou: \(error.localizedDescription)") }
        }
    }

    private func stopLive() {
        liveText = ""; liveFinals = []
        if let old = liveFeed.replace(with: nil) { Task.detached { await old.stop() } }
    }

    func cancel() {
        DiagLog.write("ditado: cancelado")
        closeCapture()
        stopChunking(discard: true)
        _ = recorder.stop()
        meetingAudio.end()
        contextTask?.cancel()
        // Esc durante "a processar": o resultado deixa de ser colado.
        pipelineTask?.cancel(); pipelineTask = nil
        hotkeys.reset()
        phase = .idle
        level = 0
        hideOverlay()
    }

    func finish() {
        guard case .recording = phase else { return }
        closeCapture()
        chunkTimer?.invalidate(); chunkTimer = nil
        let samples = recorder.stop()
        level = 0
        hotkeys.reset()
        meetingAudio.end()
        Sounds.play(.stop)
        let audioSeconds = AudioUtils.duration(samples)
        DiagLog.write(String(format: "ditado: fim, %.1f s de áudio, nível %.4f", audioSeconds, AudioUtils.rms(samples)))
        guard audioSeconds >= 0.3 else { cancel(); return }
        guard AudioUtils.rms(samples) > 0.002 else { fail("Não ouvi nada. Verifica o microfone."); return }
        phase = .processing(mode)
        let mode = self.mode
        let tEnd = Date()
        let pending = chunkTasks, start = chunkStart, failed = chunkFailed
        var chunkSeconds: Double? = nil
        chunkTasks = []; chunkStart = 0; chunkFailed = false
        pipelineTask = Task {
            let ctx = await contextTask?.value
            DiagLog.write(String(format: "tempo: espera pelo contexto %.2fs", Date().timeIntervalSince(tEnd)))
            var pre: String? = nil
            if !pending.isEmpty && !failed {
                // Só falta transcrever o último pedaço; os anteriores já estão feitos ou a meio.
                let tail = Array(samples[min(start, samples.count)...])
                let tailTask = Task { try await self.transcribeChunk(tail) }
                do {
                    var parts: [String] = []
                    for t in pending + [tailTask] { parts.append(try await t.value) }
                    pre = parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
                    chunkSeconds = Date().timeIntervalSince(tEnd)
                    DiagLog.write(String(format: "tempo: %d pedaços, último pronto %.2fs depois de largar", pending.count + 1, Date().timeIntervalSince(tEnd)))
                } catch {
                    DiagLog.write("pedaços: falhou (\(error.localizedDescription)), a transcrever tudo de uma vez")
                }
            }
            await runPipeline(samples: samples, mode: mode, context: ctx, audioSeconds: audioSeconds, pretranscribed: pre,
                              pretranscribeSeconds: chunkSeconds)
        }
    }

    // MARK: Pipeline

    struct PipelineResult { var raw = ""; var final = ""; var transcriptionEngine = ""; var processor = ""; var transcribeSeconds = 0.0; var totalSeconds = 0.0; var error: String? }

    @discardableResult
    func runPipeline(samples: [Float], mode: DictationMode, context: DictationContext?, audioSeconds: Double, dryRun: Bool = false,
                     pretranscribed: String? = nil, pretranscribeSeconds: Double? = nil, audioFile: String? = nil) async -> PipelineResult {
        var result = PipelineResult()
        let started = Date()
        let s = Settings.shared
        let store = DataStore.shared
        if pretranscribed == nil, !dryRun { CostMeter.shared.reset() }
        let audioName = dryRun ? "" : (audioFile ?? AudioArchive.reserveName())
        // O áudio grava-se em segundo plano, só depois de colar (ou de falhar).
        defer { if !dryRun, audioFile == nil { AudioArchive.writeInBackground(samples, name: audioName) } }
        /// Ditado que falhou: fica no histórico com o áudio, para o ouvir ou tentar outra vez.
        func recordFailure(_ message: String) {
            failedAudio = (samples, mode, audioSeconds, audioName)
            store.addHistory(HistoryEntry(appName: context?.appName ?? "", bundleID: context?.bundleID ?? "", mode: mode.rawValue,
                                          rawText: "", finalText: "", transcriptionEngine: "", cleanupEngine: "Falhou: " + message,
                                          audioSeconds: audioSeconds, processingSeconds: Date().timeIntervalSince(started),
                                          costUSD: CostMeter.shared.value, audioFile: audioName))
            fail(message)
        }
        let dict = TestOverrides.dictionary ?? store.dictionary().map { (term: $0.term, variants: $0.variants) }
        let snippets = TestOverrides.snippets ?? store.snippets().map { (trigger: $0.trigger, expansion: $0.expansion) }
        var vocabulary = dict.map(\.term)
        if let ctx = context, s.useScreenContext { vocabulary += ctx.properNouns }

        // 1. Transcrição
        let (raw, engineName): (String, String)
        do {
            if let pretranscribed { (raw, engineName) = (pretranscribed, currentEngine().name + " (por pedaços)") }
            else { (raw, engineName) = try await transcribe(samples: samples, vocabulary: vocabulary) }
        } catch {
            result.error = "Transcrição: \(error.localizedDescription)"
            if !dryRun, !Task.isCancelled { recordFailure(result.error!) }
            return result
        }
        let tTranscribe = pretranscribeSeconds ?? Date().timeIntervalSince(started)
        let cleanedRaw = TranscriptCleaner.clean(raw)
        guard !cleanedRaw.isEmpty else { result.error = "Não percebi nada."; if !dryRun { recordFailure("Não percebi nada. Tenta outra vez.") }; return result }
        result.raw = cleanedRaw; result.transcriptionEngine = engineName; result.transcribeSeconds = tTranscribe

        // 2. Processamento
        var final: String
        var processorName = "regras locais"
        if mode == .command {
            var selection = context?.selectedText ?? ""
            if selection.isEmpty, !dryRun, context?.isSecureField != true { selection = await TextInserter.copySelection() }
            let system = Prompts.commandSystem
            let user = Prompts.commandUser(instruction: cleanedRaw, selection: selection, context: context)
            do {
                let (out, name) = try await process(provider: s.commandProvider, system: system, user: user, command: true)
                final = LocalRules.stripWrapping(out); processorName = name
            } catch {
                result.error = "Modo comando: \(error.localizedDescription)"
                if !dryRun, !Task.isCancelled { recordFailure(result.error!) }
                return result
            }
        } else {
            let (withMarkers, snippetMap) = LocalRules.extractSnippets(cleanedRaw, snippets: snippets)
            let corrected = LocalRules.applyDictionary(LocalRules.removeFillers(withMarkers), entries: dict)
            let onlySnippet = withMarkers.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)).range(of: "^\\[\\[SNIPPET_\\d+\\]\\]$", options: .regularExpression) != nil
            if s.cleanup == .off || onlySnippet {
                final = onlySnippet ? withMarkers.trimmingCharacters(in: .whitespacesAndNewlines) : LocalRules.basicCleanup(corrected)
            } else if corrected.split(whereSeparator: \.isWhitespace).count <= Self.shortDictationWords {
                // Ditado curto ("ok", "obrigado"): a IA não acrescenta nada e custa cerca de 1 s.
                final = LocalRules.basicCleanup(LocalRules.applyFuzzyTerms(corrected, terms: dict.map(\.term)))
            } else {
                // Ditado longo: de uma vez, a limpeza levava 15 s para 214 s de fala.
                // Por blocos em paralelo, demora o mesmo que um bloco.
                let tClean = Date()
                let blocks = LocalRules.splitForCleanup(corrected, target: Self.cleanupBlockWords)
                let tasks = blocks.map { block in
                    let (system, user) = Prompts.cleanup(raw: block, context: s.useScreenContext ? context : nil, glossary: dict.map(\.term))
                    return Task { try await self.process(provider: s.cleanup, system: system, user: user) }
                }
                var outs: [String] = [], failures: [String] = []
                for (block, task) in zip(blocks, tasks) {
                    do {
                        let (out, name) = try await task.value
                        outs.append(LocalRules.stripWrapping(out)); processorName = name
                    } catch {
                        // Nunca perder o ditado: esse bloco vai com a limpeza mínima.
                        outs.append(LocalRules.basicCleanup(block)); failures.append(error.localizedDescription)
                    }
                }
                final = outs.joined(separator: outs.contains { $0.contains("\n") } ? "\n\n" : " ")
                // Validar a resposta completa antes de expandir snippets. Uma recusa cola a transcrição com as regras locais.
                let guarda = LocalRules.guardaLimpeza(transcricao: cleanedRaw, final: final)
                if guarda.recusado {
                    DiagLog.write("limpeza: recusada motivo=\(guarda.motivo) transcricao=\(cleanedRaw.count) final=\(final.count)")
                    final = LocalRules.basicCleanup(LocalRules.applyFuzzyTerms(corrected, terms: dict.map(\.term)))
                    processorName = "regras locais (limpeza recusada: \(guarda.motivo))"
                } else {
                    let mantidas = LocalRules.manterE(original: corrected, limpo: final)
                    if mantidas.desfeitas > 0 { DiagLog.write("limpeza: \(mantidas.desfeitas) «e» trocado(s) pela limpeza, reposto(s)") }
                    final = mantidas.texto
                }
                if failures.count == blocks.count { processorName = "regras locais (falhou: \(failures[0]))" }
                else if !failures.isEmpty { processorName += " (\(failures.count) de \(blocks.count) blocos sem IA)" }
                DiagLog.write(String(format: "tempo: limpeza %.2fs em %d bloco(s)", Date().timeIntervalSince(tClean), blocks.count))
                final = LocalRules.applyDictionary(final, entries: dict)
            }
            final = LocalRules.semVirgulaAntesDeE(final)
            final = LocalRules.capitalizeStart(final)
            final = LocalRules.restoreSnippets(final, map: snippetMap)
        }
        let total = Date().timeIntervalSince(started)
        lastTimings = String(format: "transcrição %.1fs, total %.1fs", tTranscribe, total)
        result.final = final; result.processor = processorName; result.totalSeconds = total
        if dryRun { return result }
        if Task.isCancelled { DiagLog.write("ditado: cancelado antes de colar"); return result }

        // 3. Colar
        let canPaste = context?.hasEditableFocus ?? true
        TextInserter.paste(final, keepInClipboard: !canPaste)
        lastResult = final
        store.addHistory(HistoryEntry(appName: context?.appName ?? "", bundleID: context?.bundleID ?? "", mode: mode.rawValue,
                                      rawText: cleanedRaw, finalText: final, transcriptionEngine: engineName,
                                      cleanupEngine: processorName, audioSeconds: audioSeconds, processingSeconds: total,
                                      transcribeSeconds: tTranscribe, costUSD: CostMeter.shared.value, audioFile: audioName))
        failedAudio = nil
        if canPaste, mode != .command { CorrectionLearner.shared.watch(pasted: final) }
        DiagLog.write("ditado: colado (\(engineName) + \(processorName), \(String(format: "%.1f", total)) s)")
        phase = .done(canPaste ? "Colado" : "Copiado para a área de transferência")
        scheduleReset(after: canPaste ? 0.9 : 2.2)
        return result
    }

    /// Até este número de palavras o ditado não passa pela IA de limpeza.
    static let shortDictationWords = 3
    /// Tamanho dos blocos da limpeza paralela (~40 s de fala); até 1,5 × isto vai num só pedido.
    static let cleanupBlockWords = 100

    private func currentEngine() -> TranscriptionEngine {
        switch Settings.shared.transcription {
        case .local: return WhisperKitEngine()
        case .openrouter: return OpenRouterTranscription()
        case .openai, .groq: return OpenAICompatibleTranscription(provider: Settings.shared.transcription)
        }
    }

    // MARK: Pedaços

    private func startChunking() {
        chunkStart = 0; chunkTasks = []; chunkFailed = false
        let dict = TestOverrides.dictionary ?? DataStore.shared.dictionary().map { (term: $0.term, variants: $0.variants) }
        chunkVocabulary = dict.map(\.term)
        chunkTimer?.invalidate()
        chunkTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.maybeCutChunk() }
        }
    }

    private func stopChunking(discard: Bool) {
        chunkTimer?.invalidate(); chunkTimer = nil
        if discard { chunkTasks.forEach { $0.cancel() } }
        chunkTasks = []; chunkStart = 0; chunkFailed = false
    }

    /// A cada ~10 s de fala, corta numa pausa e manda esse pedaço transcrever já.
    private func maybeCutChunk() {
        let rate = Int(AudioRecorder.sampleRate)
        let total = recorder.sampleCount
        guard total - chunkStart >= 10 * rate else { return }
        let recent = recorder.slice(chunkStart..<total)
        let forced = total - chunkStart >= 25 * rate
        guard let cutRel = AudioUtils.quietCut(recent, searchLast: forced ? 3 : 2) ?? (forced ? recent.count : nil) else { return }
        let piece = Array(recent[0..<cutRel])
        chunkStart += cutRel
        chunkTasks.append(Task { try await self.transcribeChunk(piece) })
        DiagLog.write(String(format: "pedaços: enviado pedaço de %.1f s", Double(piece.count) / AudioRecorder.sampleRate))
    }

    private func transcribeChunk(_ samples: [Float]) async throws -> String {
        guard AudioUtils.rms(samples) > 0.002 else { return "" }
        let text = try await currentEngine().transcribe(samples: samples, language: Settings.shared.language, vocabulary: chunkVocabulary)
        return TranscriptCleaner.clean(text)
    }

    private func transcribe(samples: [Float], vocabulary: [String]) async throws -> (String, String) {
        let s = Settings.shared
        let primary = currentEngine()
        do {
            return (try await primary.transcribe(samples: samples, language: s.language, vocabulary: vocabulary), primary.name)
        } catch {
            guard s.transcription.isCloud, s.fallbackToLocal, LocalWhisper.shared.isDownloaded(s.localModel) else { throw error }
            let local = WhisperKitEngine()
            return (try await local.transcribe(samples: samples, language: s.language, vocabulary: vocabulary), local.name + " (reserva)")
        }
    }

    private func process(provider: CleanupProvider, system: String, user: String, command: Bool = false) async throws -> (String, String) {
        guard let p = Processors.make(provider, command: command) else { throw EngineError("Escolhe um motor de IA nas definições.") }
        do {
            return (try await p.complete(system: system, user: user), p.name)
        } catch {
            guard provider.isCloud, Settings.shared.fallbackToLocal, AppleLocalProcessor.isAvailable else { throw error }
            let local = AppleLocalProcessor()
            return (try await local.complete(system: system, user: user), local.name + " (reserva)")
        }
    }

    /// Volta a processar o áudio do último ditado que falhou, no sítio onde o cursor está agora.
    func retryLast() {
        guard let f = failedAudio, !isBusy else { return }
        if case .recording = phase { return }
        resetTask?.cancel()
        DiagLog.write("ditado: a tentar outra vez (\(String(format: "%.1f", f.seconds)) s de áudio)")
        phase = .processing(f.mode)
        showOverlay()
        let s = Settings.shared
        pipelineTask = Task {
            let ctx = await Task.detached(priority: .userInitiated) {
                ContextReader.capture(readText: s.useScreenContext, enhanceElectron: s.enhanceElectronAX)
            }.value
            await runPipeline(samples: f.samples, mode: f.mode, context: ctx, audioSeconds: f.seconds, audioFile: f.file)
        }
    }

    /// Aviso curto na barra (ex.: palavra aprendida), só quando não está a gravar nem a processar.
    func notify(_ message: String) {
        guard case .idle = phase else { return }
        phase = .done(message)
        showOverlay()
        scheduleReset(after: 2.5)
    }

    private func fail(_ message: String) {
        // Cancelado com Esc: o erro do pedido interrompido não interessa à pessoa.
        if Task.isCancelled { return }
        meetingAudio.end()
        DiagLog.write("ditado: ERRO \(message)")
        phase = .failed(message)
        showOverlay()
        // Erros ficam mais tempo à vista (a HIG desaconselha avisos que somem depressa).
        scheduleReset(after: 6)
    }

    private func scheduleReset(after seconds: Double) {
        resetTask?.cancel()
        resetTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            guard !Task.isCancelled else { return }
            if case .recording = phase { return }
            phase = .idle
            hideOverlay()
        }
    }
}

/// Usado só pelo modo de teste, para não tocar na base de dados real.
enum TestOverrides {
    static var dictionary: [(term: String, variants: [String])]?
    static var snippets: [(trigger: String, expansion: String)]?
}

enum Sounds {
    enum Kind { case start, stop }
    static func play(_ k: Kind) {
        guard Settings.shared.playSounds else { return }
        NSSound(named: k == .start ? "Tink" : "Pop")?.play()
    }
}

/// Passa o áudio da thread de áudio para a sessão ao vivo do ditado em curso.
private final class LiveFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var session: MeetingLiveTranscriber?
    @discardableResult func replace(with new: MeetingLiveTranscriber?) -> MeetingLiveTranscriber? {
        lock.lock(); defer { lock.unlock() }
        let old = session; session = new; return old
    }
    func isCurrent(_ s: MeetingLiveTranscriber) -> Bool { lock.lock(); defer { lock.unlock() }; return session === s }
    func feed(_ samples: [Float]) {
        lock.lock(); let s = session; lock.unlock()
        s?.feed(samples)
    }
}
