import Foundation

/// Corre o pipeline completo sobre um ficheiro de áudio e imprime o resultado em JSON (não cola nada).
///
/// Opções: --transcription local|openai|groq  --cleanup off|appleLocal|claudeAPI|claudeCode|openai
///         --command "instrução"  --selection "texto"  --app Slack  --category chat|email|code|document|other
enum TestRunner {
    static func start() {
        Task { @MainActor in
            let a = CommandLine.arguments
            func arg(_ n: String) -> String? { a.firstIndex(of: n).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
            let s = Settings.shared
            // Não persistir as escolhas do teste nas preferências reais.
            let saved = (s.transcription, s.cleanup, s.commandProvider)
            if let t = arg("--transcription"), let p = TranscriptionProvider(rawValue: t) { s.transcription = p }
            if let c = arg("--cleanup"), let p = CleanupProvider(rawValue: c) { s.cleanup = p; s.commandProvider = p == .off ? .appleLocal : p }
            if let d = arg("--dict") { // "Syntec=Sinted,sin tec;Lift Fitness=lift fit"
                TestOverrides.dictionary = d.split(separator: ";").map { e in
                    let parts = e.split(separator: "=", maxSplits: 1).map(String.init)
                    return (term: parts[0], variants: parts.count > 1 ? parts[1].split(separator: ",").map(String.init) : [])
                }
            }
            if let sn = arg("--snippet") { // "a minha morada=Rua X, 10, Lisboa"
                let parts = sn.split(separator: "=", maxSplits: 1).map(String.init)
                TestOverrides.snippets = [(trigger: parts[0], expansion: parts.count > 1 ? parts[1] : "")]
            }
            var out: [String: Any] = [:]
            do {
                let samples = try AudioUtils.load(url: URL(fileURLWithPath: arg("--test-file")!))
                var ctx = DictationContext()
                ctx.appName = arg("--app") ?? "Teste"
                ctx.category = AppCategory(rawValue: arg("--category") ?? "other") ?? .other
                ctx.selectedText = arg("--selection") ?? ""
                ctx.hasEditableFocus = true
                let mode: DictationMode = arg("--command") != nil || a.contains("--command-mode") ? .command : .pushToTalk
                // Como na app real: o modelo local já está carregado antes do ditado.
                if s.transcription == .openrouter { await OpenRouterCatalog.shared.load() }
                if s.transcription == .local { await LocalWhisper.shared.prepare(s.localModel) }
                if s.cleanup == .appleLocal || s.commandProvider == .appleLocal { AppleLocalProcessor.prewarm(); try? await Task.sleep(nanoseconds: 2_000_000_000) }
                if s.cleanup == .claudeCode || s.commandProvider == .claudeCode {
                    ClaudeCodeProcessor.shared.warmUp()
                    try? await Task.sleep(nanoseconds: 9_000_000_000) // deixa o processo aquecer, como na app real
                }
                let r = await DictationController.shared.runPipeline(samples: samples, mode: mode, context: ctx,
                                                                      audioSeconds: AudioUtils.duration(samples), dryRun: true)
                out = ["audio_s": AudioUtils.duration(samples), "raw": r.raw, "final": r.final, "transcription": r.transcriptionEngine,
                       "processor": r.processor, "transcribe_s": r.transcribeSeconds, "total_s": r.totalSeconds, "error": r.error ?? NSNull()]
            } catch {
                out = ["error": error.localizedDescription]
            }
            (s.transcription, s.cleanup, s.commandProvider) = saved
            let data = try! JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .withoutEscapingSlashes])
            print(String(data: data, encoding: .utf8)!)
            ClaudeCodeProcessor.shared.shutdown()
            exit(0)
        }
    }
}
