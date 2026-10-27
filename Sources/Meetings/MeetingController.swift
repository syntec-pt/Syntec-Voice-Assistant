import AppKit
import AVFoundation
import Combine
import Network

@MainActor
final class MeetingController: ObservableObject {
    static let shared = MeetingController()
    @Published private(set) var current: Meeting?
    @Published private(set) var state: MeetingState = .idle
    @Published private(set) var sourceStatus: [MeetingSource: String] = [:]
    @Published private(set) var levels: [MeetingSource: Float] = [:]
    @Published private(set) var replyThinking = false
    private let usesOverlay: Bool
    /// Últimas frases do som do Mac, transcritas no próprio Mac enquanto a pessoa fala.
    @Published private(set) var liveText = ""
    @Published private(set) var issue = ""
    @Published private(set) var transitioning = false
    @Published private var running = Set<String>()
    @Published private var summarizing = false
    private let store: MeetingStore
    private let dependencies: MeetingDependencies
    private let folder: URL
    private var captures: [MeetingSource: any MeetingCapture] = [:]
    private var writers: [MeetingSource: MeetingAudioWriter] = [:]
    private var tokens: [MeetingSource: UUID] = [:]
    private var observers: [NSObjectProtocol] = []
    private var monitor: NWPathMonitor?
    private var online: Bool
    private var networkWaiting = Set<String>()
    private var recovered = Set<UUID>()
    private var sleepPending = false
    private var notesRequest = MeetingPrompts.Request()
    private var generation = 0
    private var microphoneChange = 0
    private var systemHeardSignal = false
    private var captureFailed = false
    private var lastSpeech: Date?
    private var lastSpeechBlock: Date?
    private var live: MeetingLiveTranscriber?
    private var liveDelays: [Double] = []
    private var liveFinals: [String] = []
    private var livePhrases: [MeetingLivePhrase] = []
    private var liveQuestion = MeetingLiveQuestion()
    private var repliesObservation: AnyCancellable?
    private lazy var replies = MeetingLiveReplies(
        enabled: { [weak self] in self?.dependencies.liveRepliesEnabled() == true && self?.state == .recording },
        now: dependencies.replyNow, wait: dependencies.replyWait,
        complete: dependencies.reply, present: dependencies.presentReply,
        thinking: { [weak self] value in
            guard let self else { return }
            self.replyThinking = value
            if self.usesOverlay {
                if value { OverlayController.shared.show() }
                else if case .idle = DictationController.shared.phase { OverlayController.shared.hide() }
            }
        })

    private var microphoneObservation: AnyCancellable?
    var isActive: Bool { transitioning || [.recording, .paused, .resuming, .finalizing].contains(state) }
    /// O ditado só deixa o som do Mac ligado enquanto a reunião o pode captar; a terminar já não capta.
    var capturesMacAudio: Bool {
        [.recording, .paused, .resuming].contains(state) || (transitioning && state != .finalizing)
    }
    var canStart: Bool { !isActive && !summarizing }
    var now: Date { dependencies.now() }

    init(store: MeetingStore? = nil, folder: URL? = nil,
         dependencies: MeetingDependencies? = nil, observeSystem: Bool = true) {
        usesOverlay = observeSystem
        self.store = store ?? .shared; self.folder = folder ?? AudioArchive.folder
        self.dependencies = dependencies ?? MeetingDependencies()
        online = !observeSystem
        if observeSystem {
            repliesObservation = Settings.shared.$suggestMeetingReplies.dropFirst().sink { [weak self] enabled in
                MainActor.assumeIsolated { if !enabled { self?.resetReplies() } }
            }
            microphoneObservation = Settings.shared.$microphoneUID.dropFirst().sink { [weak self] _ in
                MainActor.assumeIsolated { self?.microphoneConfigurationChanged() }
            }
            let center = NSWorkspace.shared.notificationCenter
            observers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in await self?.willSleep() }
            })
            observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in await self?.didWake() }
            })
            let pathMonitor = NWPathMonitor(); monitor = pathMonitor
            pathMonitor.pathUpdateHandler = { [weak self] path in
                let available = path.status == .satisfied
                Task { @MainActor in self?.networkChanged(available) }
            }
            pathMonitor.start(queue: DispatchQueue(label: "agency.syntec.meeting.network"))
            Task { [weak self] in await self?.recover() }
        }
    }

    func start() async {
        guard canStart else { showFailure("Termina a reunião ou aguarda a geração das notas antes de iniciar outra."); return }
        transitioning = true
        defer { transitioning = false }
        if let message = await dependencies.startIssue() { showFailure(message); return }
        issue = ""
        resetReplies(); livePhrases = []; notesRequest = MeetingPrompts.Request()
        let meeting = Meeting(); meeting.startedAt = now
        store.context.insert(meeting); store.context.insert(MeetingHumanNotes(meetingID: meeting.id))
        current = meeting; sourceStatus = [:]; levels = [:]; captureFailed = false
        systemHeardSignal = false; generation += 1
        lastSpeech = nil; lastSpeechBlock = nil
        let revision = generation
        do {
            try store.save()
            try await startSource(.microphone, meeting: meeting)
            guard revision == generation, !sleepPending else { await stopSources(); return }
            // Uma falha do sistema não deve perder a voz do microfone.
            do { try await startSource(.system, meeting: meeting) }
            catch {
                await stopSource(.system)
                openGap(source: "system", reason: "Captura do som do Mac indisponível")
                showFailure(error.localizedDescription); sourceStatus[.system] = "Sem captura"
            }
            guard revision == generation, !sleepPending else { await stopSources(); return }
            setState(.recording)
            DiagLog.write("reunião: início \(meeting.id)")
        } catch {
            await stopSources(); meeting.endedAt = now; setState(.interrupted); showFailure(error.localizedDescription)
        }
    }

    private func startSource(_ source: MeetingSource, meeting: Meeting) async throws {
        let token = UUID(); tokens[source] = token
        let writer = MeetingAudioWriter(folder: folder, meetingID: meeting.id, source: source,
            offset: max(0, now.timeIntervalSince(meeting.startedAt)),
            firstBlock: !(try store.segments(meeting.id)).contains { $0.source == source.rawValue },
            onBlock: { [weak self] block in
                MainActor.assumeIsolated { self?.receive(block, meeting: meeting) }
            }, onFailure: { [weak self] message in
                MainActor.assumeIsolated {
                    guard let self, self.tokens[source] == token else { return }
                    self.captureDidFail(message)
                }
            }, onMeter: { [weak self] level, seconds, zero in
                MainActor.assumeIsolated {
                    guard let self, self.tokens[source] == token else { return }
                    self.levels[source] = min(1, level * 8)
                    if level > MeetingVoice.rmsThreshold { self.lastSpeech = self.now }
                    if source == .system { self.systemMeter(level: level, seconds: seconds, zero: zero) }
                }
            })
        writers[source] = writer
        if source == .system, dependencies.liveTranscription() { startLive(writer: writer, meeting: meeting) }
        let capture = dependencies.capture(source); captures[source] = capture
        if source == .microphone {
            capture.onInterruption = { [weak self] in
                Task { @MainActor in
                    guard let self, self.tokens[source] == token else { return }
                    self.microphoneConfigurationChanged()
                }
            }
        }
        try await capture.start(writer: writer)
        sourceStatus[source] = source == .system && !systemHeardSignal ? "Sem som até agora" : "A captar"
    }
    private func stopSource(_ source: MeetingSource) async {
        let capture = captures.removeValue(forKey: source)
        let writer = writers.removeValue(forKey: source)
        let session = source == .system ? live : nil
        if source == .system { live = nil }
        tokens.removeValue(forKey: source); levels[source] = 0
        writer?.seal()
        await capture?.stop()
        if let writer { await writer.finish() }
        await session?.stop()
    }
    /// Uma peça presa (CoreAudio, análise ao vivo) não pode deixar a reunião eternamente a terminar.
    private func stopSources() async {
        let race = MeetingStopRace()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            Task { @MainActor in
                await self.stopSourcesNow()
                if !race.done { race.done = true; continuation.resume() }
            }
            Task { @MainActor in
                let limit = self.dependencies.stopLimit
                try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
                if !race.done {
                    race.done = true; continuation.resume()
                    DiagLog.write("reunião: paragem das fontes presa há \(Int(limit)) s, a continuar sem ela")
                }
            }
        }
    }
    private func stopSourcesNow() async {
        // Desliga ambas antes de esperar pela escrita das caudas.
        for writer in writers.values { writer.seal() }
        await withTaskGroup(of: Void.self) { group in
            for capture in captures.values { group.addTask { await capture.stop() } }
        }
        captures = [:]
        for source in MeetingSource.allCases { await stopSource(source) }
    }

    func pause() async {
        guard state == .recording, !transitioning else { return }
        transitioning = true; generation += 1; setState(.paused)
        openGap(source: "all", reason: "Pausa da gravação")
        await stopSources(); transitioning = false
    }
    func resume() async {
        guard state == .paused, !transitioning else { return }
        setState(.resuming)
        await restart(sources: MeetingSource.allCases, reason: "Pausa da gravação", initialWait: 0)
    }
    func willSleep() async {
        guard [.recording, .resuming].contains(state) else { return }
        generation += 1; sleepPending = true; setState(.resuming)
        openGap(source: "all", reason: "Mac em repouso")
        transitioning = true; await stopSources(); transitioning = false
    }
    func didWake() async {
        guard sleepPending else { return }
        while transitioning { await dependencies.wait(0.02) }
        guard sleepPending, state == .resuming else { return }
        sleepPending = false
        await restart(sources: MeetingSource.allCases, reason: "Mac em repouso", initialWait: 2)
    }
    func microphoneConfigurationChanged() {
        guard state == .recording else { return }
        microphoneChange += 1
        let change = microphoneChange
        Task { [weak self] in
            guard let self else { return }
            await self.dependencies.wait(0.5)
            guard self.microphoneChange == change, self.state == .recording, !self.transitioning else { return }
            self.setState(.resuming)
            self.openGap(source: "microphone", reason: "Troca de microfone")
            await self.stopSource(.microphone)
            await self.restart(sources: [.microphone], reason: "Troca de microfone", initialWait: 0)
        }
    }
    private func restart(sources: [MeetingSource], reason: String, initialWait: Double) async {
        guard let current, !transitioning else { return }
        transitioning = true
        defer { transitioning = false }
        let revision = generation
        await dependencies.wait(initialWait)
        for attempt in 1...3 {
            guard revision == generation, state == .resuming, !sleepPending else { return }
            do {
                for source in sources { try await startSource(source, meeting: current) }
                guard revision == generation, state == .resuming, !sleepPending else { await stopSources(); return }
                closeGaps(reason: reason); setState(.recording)
                return
            } catch {
                for source in sources { await stopSource(source) }
                DiagLog.write("reunião: retoma \(reason), tentativa \(attempt): \(error.localizedDescription)")
                if attempt < 3 { await dependencies.wait(Double(attempt) * 2) }
            }
        }
        guard revision == generation else { return }
        captureFailed = true; current.endedAt = now; setState(.interrupted)
        await stopSources(); closeGaps()
        showFailure("Não foi possível retomar a gravação após três tentativas. \(reason).")
    }

    /// Uma sessão por arranque do som do Mac: depois de um intervalo o relógio recomeça e o atraso continua certo.
    private func startLive(writer: MeetingAudioWriter, meeting: Meeting) {
        let offset = max(0, now.timeIntervalSince(meeting.startedAt))
        let file = AppPaths.support.appendingPathComponent("reunioes-ao-vivo", isDirectory: true)
            .appendingPathComponent("\(meeting.id.uuidString).tsv")
        let token = tokens[.system]
        let session = MeetingLiveTranscriber(onPartial: { [weak self] text in
            Task { @MainActor in
                guard let self, self.tokens[.system] == token else { return }
                self.showLive(partial: text)
            }
        }, onFinal: { [weak self] final in
            Task { @MainActor in
                guard let self, self.current?.id == meeting.id, self.tokens[.system] == token else { return }
                self.recordLive(final, offset: offset, file: file)
            }
        })
        live = session
        writer.onPCM = { [weak session] samples in session?.feed(samples) }
        let locale = MeetingLiveTranscriber.locale(for: dependencies.language())
        Task {
            do { try await session.start(locale: locale); DiagLog.write("ao vivo: a ouvir o som do Mac (\(locale.identifier))") }
            catch { DiagLog.write("ao vivo: não arrancou: \(error.localizedDescription)") }
        }
    }
    func showLive(partial: String) {
        guard state == .recording, MeetingLiveText.hasLetters(partial) else { return }
        liveQuestion.update(partial)
        liveText = (liveFinals.suffix(1) + [partial]).joined(separator: " ")
    }
    func recordLive(_ final: MeetingLiveTranscriber.Final, offset: Double, file: URL, source: MeetingSource = .system) {
        guard MeetingLiveText.hasLetters(final.text), let current,
              [.recording, .paused, .resuming, .finalizing].contains(state) else { return }
        let phrase = MeetingLivePhrase(source: source, end: offset + final.audioEnd, text: final.text)
        livePhrases.append(phrase)
        if source == .system, state == .recording, dependencies.liveRepliesEnabled(),
           liveQuestion.candidate(final.text, end: phrase.end) != nil {
            submitReply(phrase)
        }
        let cutoff = max(phrase.end, now.timeIntervalSince(current.startedAt)) - 90
        livePhrases.removeAll { $0.end < cutoff }
        liveDelays.append(final.delay)
        liveFinals.append(final.text); if liveFinals.count > 4 { liveFinals.removeFirst() }
        liveText = liveFinals.suffix(2).joined(separator: " ")
        let words = final.text.split(whereSeparator: { $0.isWhitespace }).count
        DiagLog.write(String(format: "ao vivo: frase fechada %.2fs depois do fim (%d palavras)", final.delay, words))
        let line = String(format: "%.1f\t%.2f\t", offset + final.audioEnd, final.delay) + final.text.replacingOccurrences(of: "\n", with: " ") + "\n"
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let handle = try? FileHandle(forWritingTo: file) {
                defer { try? handle.close() }
                try handle.seekToEnd(); try handle.write(contentsOf: Data(line.utf8))
            } else {
                try Data(("início_s\tatraso_s\ttexto\n" + line).utf8).write(to: file)
            }
        } catch { DiagLog.write("ao vivo: não foi possível guardar a frase: \(error.localizedDescription)") }
    }

    func systemMeter(level: Float, seconds: Double, zero: Bool) {
        guard state == .recording else { return }
        if !zero { systemHeardSignal = true }
        sourceStatus[.system] = systemHeardSignal ? "A captar" : "Sem som até agora"
        guard dependencies.liveRepliesEnabled(), let current,
              let text = liveQuestion.meter(level: level, seconds: seconds, end: now.timeIntervalSince(current.startedAt)) else { return }
        let phrase = MeetingLivePhrase(source: .system, end: max(0, now.timeIntervalSince(current.startedAt)), text: text)
        submitReply(phrase)
    }

    private func submitReply(_ phrase: MeetingLivePhrase) {
        guard let current else { return }
        let alreadyStored = livePhrases.contains { $0.source == phrase.source && $0.end == phrase.end && $0.text == phrase.text }
        let context = alreadyStored ? livePhrases : livePhrases + [phrase]
        do { replies.submit(phrase, context: context, notes: try store.notes(current.id)?.text ?? "") }
        catch { DiagLog.write("resposta ao vivo: não foi possível ler as notas: \(error.localizedDescription)") }
    }

    func finish() async {
        guard [.recording, .paused, .resuming, .interrupted].contains(state), !transitioning, current != nil else { return }
        transitioning = true; generation += 1; sleepPending = false; setState(.finalizing)
        await stopSources(); closeGaps()
        if !liveDelays.isEmpty { DiagLog.write(MeetingLiveStats.summary(liveDelays)) }
        liveDelays = []; liveFinals = []; liveText = ""
        current?.endedAt = now; persist()
        if captureFailed { setState(.interrupted) }
        transitioning = false; pump()
    }
    func interrupt(_ message: String) async {
        guard [.recording, .resuming].contains(state) else { return }
        generation += 1; current?.endedAt = now; setState(.interrupted); showFailure(message)
        openGap(source: "all", reason: message)
        await stopSources(); closeGaps()
    }
    private func captureDidFail(_ message: String) {
        captureFailed = true; showFailure(message)
        Task { await interrupt(message) }
    }
    func prepareToQuit() async {
        generation += 1; sleepPending = false
        while transitioning { await dependencies.wait(0.02) }
        guard [.recording, .paused, .resuming].contains(state) else { return }
        transitioning = true; setState(.interrupted)
        await stopSources(); closeGaps(); current?.endedAt = now
        showFailure("A app foi fechada. Os blocos guardados serão transcritos ao reabrir.")
        transitioning = false
    }
    func dictationStarted() {
        guard isActive, state != .finalizing else { return }
        openGap(source: "microphone", reason: "Ditado")
    }
    func dictationEnded() {
        closeGaps(reason: "Ditado")
        pump()
    }
    private func excludeDictation(_ segment: MeetingSegment) throws -> Bool {
        guard segment.source == MeetingSource.microphone.rawValue else { return false }
        let gaps = try store.gaps(segment.meetingID)
        guard gaps.contains(where: { gap in
            gap.source == "microphone" && gap.reason == "Ditado" && segment.start >= gap.start &&
                segment.end <= (gap.end ?? max(gap.start, now.timeIntervalSince(current?.startedAt ?? now)))
        }) else { return false }
        segment.status = "done"; segment.text = ""; segment.failure = "ditado"
        persist()
        return true
    }

    private func openGap(source: String, reason: String) {
        guard let current else { return }
        do {
            guard !(try store.gaps(current.id)).contains(where: { $0.source == source && $0.reason == reason && $0.end == nil }) else { return }
            store.context.insert(MeetingGap(meetingID: current.id, source: source,
                start: max(0, now.timeIntervalSince(current.startedAt)), reason: reason))
            persist()
        } catch { showFailure(error.localizedDescription) }
    }
    private func closeGaps(reason: String? = nil) {
        guard let current else { return }
        do {
            for gap in try store.gaps(current.id) where gap.end == nil && (reason == nil || gap.reason == reason) {
                gap.end = max(gap.start, now.timeIntervalSince(current.startedAt))
            }
            persist()
        } catch { showFailure(error.localizedDescription) }
    }

    func checkAutoFinish(absentSince: Date?, detectedApp: String?) async {
        guard [.recording, .resuming].contains(state), !transitioning, let current,
              let reason = MeetingAutoFinish.reason(now: now, started: current.startedAt,
                lastSpeech: lastSpeech, lastSpeechBlock: lastSpeechBlock,
                absentSince: absentSince, detectedApp: detectedApp) else { return }
        DiagLog.write("reunião: terminada sozinha (\(reason))")
        await finish()
    }

    func receive(_ block: MeetingAudioBlock, meeting: Meeting) {
        if block.hasSpeech, current?.id == meeting.id {
            let date = meeting.startedAt.addingTimeInterval(block.end)
            lastSpeechBlock = max(lastSpeechBlock ?? date, date)
            lastSpeech = max(lastSpeech ?? date, date)
        }
        do { try store.index(block, meetingID: meeting.id); pump() }
        catch { captureDidFail("Não foi possível guardar o índice dos blocos: \(error.localizedDescription)") }
    }
    func recover() async {
        do {
            recovered.formUnion(try store.recover(folder: folder, now: now))
            pump()
        } catch { showFailure("Recuperação: \(error.localizedDescription)") }
    }
    func networkChanged(_ available: Bool) {
        online = available
        if available { networkWaiting.removeAll(); pump() }
    }
    private func pump() {
        do {
            let all = try store.allSegments()
            for segment in all where segment.status == "pending" { _ = try excludeDictation(segment) }
            if online {
                for segment in all.sorted(by: { $0.number < $1.number }) where segment.status == "pending" && running.count < 2 {
                    guard !running.contains(segment.audioFile), !networkWaiting.contains(segment.audioFile) else { continue }
                    segment.status = "processing"; running.insert(segment.audioFile)
                    guard persist() else { running.remove(segment.audioFile); segment.status = "pending"; return }
                    Task { await transcribe(segment) }
                }
            }
            for id in recovered {
                let parts = all.filter { $0.meetingID == id }
                if !parts.contains(where: { ["pending", "processing"].contains($0.status) }),
                   let meeting = try store.meetings().first(where: { $0.id == id }) {
                    meeting.issue = "Recuperada: \(parts.filter { $0.status == "done" }.count) blocos transcritos"
                    if parts.contains(where: { $0.status == "failed" }) { meeting.issue += ". Há blocos por repetir." }
                    recovered.remove(id); persist()
                }
            }
            guard state == .finalizing, !transitioning, let current, !summarizing else { return }
            let parts = all.filter { $0.meetingID == current.id }
            guard !parts.contains(where: { ["pending", "processing"].contains($0.status) }) else { return }
            if parts.contains(where: { $0.status == "failed" }) {
                setState(.interrupted); showFailure("Há blocos por transcrever. Repete os blocos que falharam antes de gerar o resumo.")
            } else { Task { await summarize() } }
        } catch { showFailure(error.localizedDescription) }
    }
    private func transcribe(_ segment: MeetingSegment) async {
        defer { running.remove(segment.audioFile); pump() }
        let url = folder.appendingPathComponent(segment.audioFile)
        while segment.attempts < 3 {
            guard online else { segment.status = "pending"; persist(); return }
            var sent = false
            do {
                let samples = try await Task.detached(priority: .utility) { try AudioUtils.load(url: url) }.value
                if try excludeDictation(segment) { return }
                if MeetingVoice.seconds(samples) < MeetingVoice.minimumSeconds {
                    segment.text = ""; segment.failure = "sem fala"
                } else {
                    guard online else { segment.status = "pending"; persist(); return }
                    segment.attempts += 1; sent = true; persist()
                    segment.text = try await dependencies.transcribe(samples, dependencies.language(), dependencies.vocabulary())
                    segment.failure = ""
                }
                segment.status = "done"
                try discardEcho(meetingID: segment.meetingID)
                persist(); return
            } catch {
                segment.failure = error.localizedDescription
                if MeetingNetworkError.matches(error) || !online {
                    if sent { segment.attempts = max(0, segment.attempts - 1) }
                    segment.status = "pending"; networkWaiting.insert(segment.audioFile); persist()
                    // Também retoma erros transitórios sem mudança de caminho (p. ex. timeout).
                    Task { [weak self] in
                        guard let self else { return }
                        await self.dependencies.wait(3)
                        self.networkWaiting.remove(segment.audioFile); self.pump()
                    }
                    return
                }
                // A leitura do WAV pode falhar antes de haver um pedido.
                if !sent { segment.attempts += 1 }
                DiagLog.write("reunião: falhou s\(segment.number), tentativa \(segment.attempts): \(error.localizedDescription)")
                persist()
                if segment.attempts < 3 { await dependencies.wait(Double(segment.attempts)) }
            }
        }
        segment.status = "failed"; persist()
    }
    private func discardEcho(meetingID: UUID) throws {
        let parts = try store.segments(meetingID).filter { $0.status == "done" }
        let others = parts.filter { $0.source == MeetingSource.system.rawValue }
        for mic in parts where mic.source == MeetingSource.microphone.rawValue && !mic.text.isEmpty {
            let fraction = others.compactMap { MeetingEcho.fraction(mic: mic.item, system: $0.item) }.max() ?? 0
            let echo = fraction >= MeetingEcho.minimumMicrophoneFraction
            DiagLog.write(String(format: "eco: s%d fração %.2f %@", mic.number, fraction, echo ? "eco" : "mantido"))
            if echo { mic.text = ""; mic.failure = "eco das colunas" }
        }
    }
    func retry(_ segment: MeetingSegment) {
        guard segment.status == "failed", !running.contains(segment.audioFile), !summarizing else { return }
        segment.attempts = 0; segment.status = "pending"; segment.failure = ""; persist(); pump()
    }
    func finalizeSaved(_ meeting: Meeting, request: MeetingPrompts.Request = MeetingPrompts.Request()) async {
        guard canStart else { return }
        do {
            current = meeting; notesRequest = request
            for segment in try store.segments(meeting.id) where segment.status == "failed" {
                segment.status = "pending"; segment.attempts = 0
            }
            recovered.remove(meeting.id)
            issue = ""; meeting.endedAt = meeting.endedAt ?? now; setState(.finalizing); pump()
        } catch { showFailure(error.localizedDescription) }
    }
    private func summarize() async {
        guard !summarizing, let current else { return }
        summarizing = true
        defer { summarizing = false }
        let started = Date(), costBefore = CostMeter.shared.value
        do {
            let notes = try store.notes(current.id)?.text ?? ""
            let items = try store.segments(current.id).filter { $0.status == "done" && !$0.text.isEmpty }.map(\.item)
            guard !items.isEmpty else { throw EngineError("Não há fala transcrita suficiente para gerar notas.") }
            let request = notesRequest
            let text = try await dependencies.generateNotes(MeetingPrompts.system(for: request.template),
                MeetingPrompts.user(notes: notes, segments: items, request: request))
            let seconds = Date().timeIntervalSince(started), cost = max(0, CostMeter.shared.value - costBefore)
            store.context.insert(MeetingGeneratedNotes(meetingID: current.id, text: text, costUSD: cost, seconds: seconds, templateID: request.template.rawValue))
            current.issue = ""; issue = ""
            setState(.ready)
            DiagLog.write(String(format: "reunião: resumo %.2fs, custo USD %.6f", seconds, cost))
        } catch {
            setState(.interrupted); showFailure("Resumo: \(error.localizedDescription)")
            DiagLog.write(String(format: "reunião: resumo falhou após %.2fs, custo reportado USD %.6f", Date().timeIntervalSince(started), max(0, CostMeter.shared.value - costBefore)))
        }
    }
    private func resetReplies() {
        liveQuestion = MeetingLiveQuestion()
        replies.reset(); dependencies.hideReply()
    }
    private func setState(_ value: MeetingState) {
        if value != .recording { resetReplies() }
        state = value; current?.state = value.rawValue; persist()
    }
    @discardableResult private func persist() -> Bool {
        do { try store.save(); return true }
        catch { showFailure("Não foi possível guardar a reunião: \(error.localizedDescription)"); return false }
    }
    private func showFailure(_ message: String) {
        issue = message; current?.issue = message
        try? store.save()
        DiagLog.write("reunião: \(message)")
    }
}

/// Quem chega primeiro (paragem ou tempo-limite) liberta a espera; o outro não volta a libertar.
@MainActor private final class MeetingStopRace { var done = false }
