import AppKit
import AVFoundation
import Combine

@MainActor
final class MeetingController: ObservableObject {
    static let shared = MeetingController()
    @Published private(set) var current: Meeting?
    @Published private(set) var state: MeetingState = .idle
    @Published private(set) var sourceStatus: [MeetingSource: String] = [:]
    @Published private(set) var issue = ""
    @Published private(set) var transitioning = false
    private var mic: MeetingMicrophoneCapture?
    private var system: MeetingSystemCapture?
    private var writers: [MeetingAudioWriter] = []
    private var segments: [MeetingSegment] = []
    @Published private var running = Set<Int>()
    @Published private var summarizing = false
    private var captureFailed = false
    private var observers: [NSObjectProtocol] = []
    private let store = MeetingStore.shared
    var blocksDictation: Bool { transitioning || [.recording, .paused, .finalizing].contains(state) }
    var canStart: Bool { !blocksDictation && !summarizing && running.isEmpty }

    private init() {
        do { try store.recover() } catch { issue = error.localizedDescription }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification,
            object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in await self?.interrupt("O Mac entrou em repouso.") }
            })

    }

    func start() async {
        guard canStart else { return }
        let dictation = DictationController.shared
        guard !dictation.isBusy else { issue = "Espera que o ditado termine."; return }
        if case .recording = dictation.phase { issue = "Termina o ditado antes de iniciar uma reunião."; return }
        transitioning = true; issue = ""
        defer { transitioning = false }
        let microphoneAllowed = Permissions.microphone == .authorized ? true : await Permissions.requestMicrophone()
        guard microphoneAllowed else {
            issue = "Autoriza o microfone nas Definições do Sistema para gravar a reunião."; return
        }
        guard Keychain.get(.openrouter) != nil else { issue = "Falta a chave do OpenRouter nas definições."; return }
        let meeting = Meeting()
        store.context.insert(meeting)
        store.context.insert(MeetingHumanNotes(meetingID: meeting.id))
        current = meeting; segments = []; sourceStatus = [:]; captureFailed = false
        do {
            try store.save()
            try startSources(meeting)
            setState(.recording)
            DiagLog.write("reunião: início \(meeting.id)")
        } catch {
            await stopSources()
            setState(.interrupted); showFailure(error.localizedDescription)
        }
    }

    private func startSources(_ meeting: Meeting) throws {
        func writer(_ source: MeetingSource) -> MeetingAudioWriter {
            MeetingAudioWriter(folder: AudioArchive.folder, meetingID: meeting.id, source: source,
                offset: Date().timeIntervalSince(meeting.startedAt),
                onBlock: { [weak self] block in
                    MainActor.assumeIsolated { self?.receive(block, meeting: meeting) }
                }, onFailure: { [weak self] message in
                    MainActor.assumeIsolated { self?.captureDidFail(message) }
                })
        }
        let a = writer(.microphone); writers.append(a)
        let mic = MeetingMicrophoneCapture(); self.mic = mic
        mic.onInterruption = { [weak self] in
            Task { @MainActor in await self?.interrupt("A configuração do microfone mudou. A gravação foi interrompida.") }
        }
        try mic.start(writer: a)
        let b = writer(.system); writers.append(b)
        let system = MeetingSystemCapture(); self.system = system
        try system.start(writer: b)
        sourceStatus = [.microphone: "A captar o microfone", .system: "A captar o som do Mac"]
    }

    private func stopSources() async {
        mic?.stop(); mic = nil
        system?.stop(); system = nil
        let pending = writers; writers = []
        for writer in pending { await writer.finish() }
    }

    func pause() async {
        guard state == .recording, !transitioning else { return }
        transitioning = true; setState(.paused)
        await stopSources()
        sourceStatus = [.microphone: "Em pausa", .system: "Em pausa"]
        transitioning = false
    }
    func resume() async {
        guard state == .paused, !transitioning, let current else { return }
        transitioning = true
        defer { transitioning = false }
        do { try startSources(current); setState(.recording) }
        catch { await stopSources(); setState(.interrupted); showFailure(error.localizedDescription) }
    }
    func finish() async {
        guard [.recording, .paused, .interrupted].contains(state), !transitioning, current != nil else { return }
        transitioning = true; setState(.finalizing)
        await stopSources()
        current?.endedAt = .now
        persist()
        sourceStatus = [.microphone: "Captura terminada", .system: "Captura terminada"]
        if captureFailed { setState(.interrupted) }
        transitioning = false
        DiagLog.write("reunião: fim da captura, \(segments.count) blocos")
        pump()
    }
    func interrupt(_ message: String) async {
        guard state == .recording, !transitioning else { return }
        transitioning = true; setState(.interrupted); showFailure(message)
        await stopSources()
        sourceStatus = [.microphone: "Interrompida", .system: "Interrompida"]
        transitioning = false
    }

    private func captureDidFail(_ message: String) {
        captureFailed = true
        showFailure(message)
        if state == .recording {
            Task { await interrupt(message) }
        } else {
            setState(.interrupted)
        }
    }

    /// Ao sair normalmente, guarda a cauda sem esperar pela nuvem.
    func prepareToQuit() async {
        while transitioning { try? await Task.sleep(nanoseconds: 20_000_000) }
        guard state == .recording || state == .paused else { return }
        transitioning = true
        setState(.interrupted)
        await stopSources()
        current?.endedAt = .now
        showFailure("A app foi fechada. Os blocos guardados podem ser retomados na lista de reuniões.")
        transitioning = false
    }

    /// A app guarda blocos completos antes de os colocar na fila da nuvem.
    private func receive(_ block: MeetingAudioBlock, meeting: Meeting) {
        guard current?.id == meeting.id else { return }
        let segment = MeetingSegment(meetingID: meeting.id, number: (segments.map(\.number).max() ?? 0) + 1,
            source: block.source, start: block.start, end: block.end, audioFile: block.filename)
        segments.append(segment); store.context.insert(segment)
        guard persist() else {
            captureDidFail("A gravação parou porque não foi possível guardar o índice dos blocos.")
            return
        }
        sourceStatus[block.source] = "Bloco guardado até \(MeetingTimeline.time(block.end))"
        DiagLog.write(String(format: "reunião: bloco s%d %@ %.2f-%.2fs", segment.number, block.source.rawValue, block.start, block.end))
        pump()
    }

    private func pump() {
        for segment in segments where segment.status == "pending" && running.count < 2 {
            segment.status = "processing"; running.insert(segment.number); persist()
            Task { await transcribe(segment) }
        }
        if state == .finalizing, !transitioning, running.isEmpty, !segments.contains(where: { $0.status == "pending" }) {
            if segments.contains(where: { $0.status == "failed" }) {
                setState(.interrupted)
                showFailure("Há blocos por transcrever. Repete os blocos que falharam antes de gerar o resumo.")
            } else if !summarizing { Task { await summarize() } }
        }
    }
    private func transcribe(_ segment: MeetingSegment) async {
        defer { running.remove(segment.number); pump() }
        let url = AudioArchive.folder.appendingPathComponent(segment.audioFile)
        for attempt in 1...3 {
            segment.attempts += 1
            do {
                // Leitura limitada a um bloco, nunca à reunião toda.
                let samples = try await Task.detached(priority: .utility) { try AudioUtils.load(url: url) }.value
                if AudioUtils.rms(samples) < 0.002 { segment.text = "" }
                else {
                    let engine = OpenRouterTranscription(modelOverride: "x-ai/grok-stt-1.0", providerOverride: Settings.shared.openRouterTranscribeProvider)
                    segment.text = try await engine.transcribe(samples: samples, language: .auto, vocabulary: [])
                }
                segment.status = "done"; segment.failure = ""; persist()
                return
            } catch {
                segment.failure = error.localizedDescription
                DiagLog.write("reunião: falhou s\(segment.number), tentativa \(segment.attempts): \(error.localizedDescription)")
                if attempt < 3 { try? await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000) }
            }
        }
        segment.status = "failed"; persist()
    }

    func retry(_ segment: MeetingSegment) {
        guard current?.id == segment.meetingID, segment.status == "failed", !summarizing else { return }
        segment.status = "pending"; segment.failure = ""; issue = ""; persist(); pump()
    }
    func finalizeSaved(_ meeting: Meeting) async {
        guard canStart else { return }
        do {
            current = meeting; segments = try store.segments(meeting.id)
            for segment in segments where segment.status != "done" { segment.status = "pending" }
            issue = ""; meeting.endedAt = meeting.endedAt ?? .now; setState(.finalizing); pump()
        } catch { showFailure(error.localizedDescription) }
    }
    private func summarize() async {
        guard !summarizing, let current else { return }
        summarizing = true
        defer { summarizing = false }
        let started = Date(), costBefore = CostMeter.shared.value
        do {
            let notes = try store.notes(current.id)?.text ?? ""
            let items = segments.filter { $0.status == "done" && !$0.text.isEmpty }.map(\.item)
            guard !items.isEmpty else { throw EngineError("Não há fala transcrita suficiente para gerar notas.") }
            let processor: TextProcessor = OpenRouterProcessor(model: "anthropic/claude-haiku-5.5", providerOverride: "google-vertex/europe", strictProvider: true)
            let text = try await processor.complete(system: MeetingPrompts.system, user: MeetingPrompts.user(notes: notes, segments: items))
            let seconds = Date().timeIntervalSince(started), cost = max(0, CostMeter.shared.value - costBefore)
            store.context.insert(MeetingGeneratedNotes(meetingID: current.id, text: text, costUSD: cost, seconds: seconds))
            current.issue = ""; issue = ""; setState(.ready)
            DiagLog.write(String(format: "reunião: resumo %.2fs, custo USD %.6f", seconds, cost))
        } catch {
            setState(.interrupted); showFailure("Resumo: \(error.localizedDescription)")
            DiagLog.write(String(format: "reunião: resumo falhou após %.2fs, custo reportado USD %.6f", Date().timeIntervalSince(started), max(0, CostMeter.shared.value - costBefore)))
        }
    }
    private func setState(_ value: MeetingState) {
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
