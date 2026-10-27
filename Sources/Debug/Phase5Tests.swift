import Foundation

@MainActor
enum Phase5Tests {
    static func run() async -> Bool {
        var ok = true
        func check(_ condition: Bool, _ name: String) {
            print("\(condition ? "OK" : "FALHA") fase 5: \(name)"); ok = ok && condition
        }
        let state = MeetingMicState(), first = UUID(), next = UUID()
        check(state.begin(first) && !state.begin(first), "begin idempotente")
        check(!state.shouldRestore, "não religa se já estava desligado")
        state.didMute()
        state.begin(next)
        state.end(first)
        check(state.wantsMute && !state.shouldRestore, "fim antigo não liberta o ditado novo")
        check(!state.end(first) && state.end(next) && state.shouldRestore, "end idempotente e só religa se desligou")
        state.didRestore()
        check(!state.shouldRestore, "reposição única")
        for name in ["cancel", "Esc", "erro", "finish"] {
            let id = UUID(); state.begin(id); state.didMute(); state.end(id)
            check(state.shouldRestore, "\(name) liberta a lease"); state.didRestore()
        }
        let endedEarly = MeetingMicState(), id = UUID()
        endedEarly.begin(id); endedEarly.end(id); endedEarly.didMute()
        check(endedEarly.shouldRestore, "AX que acaba após Esc é reposta")
        check(MeetingMicAX.microphoneState("Unmute Audio") == .off &&
              MeetingMicAX.microphoneState("Mute Audio") == .on &&
              MeetingMicAX.microphoneState("Desativar o microfone (Ctrl+D)") == .on &&
              MeetingMicAX.microphoneState("Ativar microfone") == .off &&
              MeetingMicAX.microphoneState("Configurar microfone") == nil, "títulos EN/PT e controlo negativo")
        check(MeetingMicAX.isMeetURL("https://meet.google.com/abc-defg-hij") &&
              !MeetingMicAX.isMeetURL("https://meet.google.com.evil/abc-defg-hij") &&
              !MeetingMicAX.isMeetURL("https://meet.google.com/landing"), "URL de chamada e controlos negativos")
        let start = Date(timeIntervalSince1970: 0)
        func reason(_ seconds: Double, speech: Double?, block: Double?, absent: Double?, app: String?) -> String? {
            MeetingAutoFinish.reason(now: start.addingTimeInterval(seconds), started: start,
                lastSpeech: speech.map { start.addingTimeInterval($0) },
                lastSpeechBlock: block.map { start.addingTimeInterval($0) },
                absentSince: absent.map { start.addingTimeInterval($0) }, detectedApp: app)
        }
        check(reason(121, speech: nil, block: nil, absent: 0, app: "Zoom") != nil,
              "termina após ausência e silêncio")
        check(reason(121, speech: 10, block: nil, absent: 0, app: "Zoom") == nil &&
              reason(121, speech: nil, block: nil, absent: nil, app: "Zoom") == nil &&
              reason(121, speech: nil, block: nil, absent: 0, app: nil) == nil,
              "fala recente, app presente e gravação manual não terminam aos 2 min")
        check(reason(1800, speech: 1799, block: nil, absent: nil, app: nil) != nil &&
              reason(1800, speech: nil, block: 1, absent: nil, app: nil) == nil,
              "30 min por bloco com fala, independente da app")

        let gate = DispatchSemaphore(value: 0)
        let stuck = AudioOperationQueue("teste.fila-presa")
        let began = Date()
        do {
            let _: Int = try await stuck.run(timeout: 0.05) { gate.wait(); return 1 }
            check(false, "operação presa tem de reprovar")
        } catch {
            check(error is AudioOperationTimeout && Date().timeIntervalSince(began) < 1, "prazo real sem bloquear a main")
        }
        do {
            let independent = try await AudioOperationQueue("teste.ditado-independente").run { !Thread.isMainThread }
            check(independent, "outra captura arranca com reunião presa")
        } catch { check(false, "fila independente") }
        gate.signal()
        try? await Task.sleep(nanoseconds: 30_000_000)
        check(await microphoneCoordinator(), "coordenação real sem AX: repetição, fim atrasado e estado prévio")
        check(await autoFinishController(), "fim automático percorre o controlador e gera notas")
        check(await dictation(), "ciclo real: Esc no arranque, resultado atrasado e zero amostras")
        check(await stuckStop(), "paragem presa não deixa a reunião a terminar e o ditado silencia")
        return ok
    }

    private final class Counts: @unchecked Sendable {
        private let lock = NSLock()
        private var values = (0, 0)
        func muted() { lock.lock(); values.0 += 1; lock.unlock() }
        func restored() { lock.lock(); values.1 += 1; lock.unlock() }
        var snapshot: (Int, Int) { lock.lock(); defer { lock.unlock() }; return values }
    }
    private static func microphoneCoordinator() async -> Bool {
        let counts = Counts(), gate = DispatchSemaphore(value: 0)
        let mic = MeetingMicrophoneMute(mute: {
            counts.muted(); gate.wait()
            return { counts.restored(); return true }
        })
        let first = UUID(), next = UUID()
        mic.begin(first); mic.begin(first)
        await settle { counts.snapshot.0 == 1 }
        mic.end(first); mic.end(first); mic.begin(next)
        gate.signal()
        try? await Task.sleep(nanoseconds: 40_000_000)
        guard counts.snapshot == (1, 0) else { return false }
        mic.end(first)
        try? await Task.sleep(nanoseconds: 20_000_000)
        guard counts.snapshot == (1, 0) else { return false }
        mic.end(next); mic.end(next)
        await settle { counts.snapshot.1 == 1 }
        guard counts.snapshot == (1, 1) else { return false }
        let alreadyOff = MeetingMicrophoneMute(mute: { counts.muted(); return nil })
        let off = UUID(); alreadyOff.begin(off)
        await settle { counts.snapshot.0 == 2 }
        alreadyOff.end(off)
        try? await Task.sleep(nanoseconds: 20_000_000)
        return counts.snapshot == (2, 1)
    }

    private static func autoFinishController() async -> Bool {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fase5-\(UUID())")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let store = MeetingStore(inMemory: true)
            var now = Date(timeIntervalSince1970: 1000)
            var dependencies = MeetingDependencies()
            dependencies.now = { now }; dependencies.startIssue = { nil }
            dependencies.liveTranscription = { false }; dependencies.liveRepliesEnabled = { false }
            dependencies.capture = { _ in MeetingFakeCapture(start: {}, stop: {}) }
            dependencies.transcribe = { _, _, _ in "Fala de teste" }
            dependencies.generateNotes = { _, _ in "Notas da reunião" }
            let c = MeetingController(store: store, folder: folder, dependencies: dependencies, observeSystem: false)
            await c.start()
            guard let meeting = c.current else { return false }
            let name = MeetingAudioName.make(meetingID: meeting.id, source: .system, start: 0, end: 1)
            try AudioUtils.wavData([Float](repeating: 0.2, count: 16000)).write(to: folder.appendingPathComponent(name))
            c.receive(MeetingAudioBlock(source: .system, start: 0, end: 1, filename: name), meeting: meeting)
            await settle { (try? store.segments(meeting.id).first?.status) == "done" }
            now = now.addingTimeInterval(122)
            await c.checkAutoFinish(absentSince: meeting.startedAt, detectedApp: nil)
            guard c.state == .recording else { return false }
            await c.checkAutoFinish(absentSince: meeting.startedAt, detectedApp: "us.zoom.xos")
            await settle { c.state == .ready }
            let count = try store.generated(meeting.id).count
            return c.state == .ready && meeting.endedAt == now && count == 1
        } catch { print("FALHA fim automático: \(error)"); return false }
    }

    private final class Recorder: DictationRecording {
        var onLevel: ((Float) -> Void)?
        var sampleCount = 0
        var starts = 0
        var delayed = false
        var pending: [CheckedContinuation<Void, Never>] = []
        func start() async throws {
            starts += 1
            if delayed { await withCheckedContinuation { pending.append($0) } }
        }
        func stop() -> [Float] { [] }
        func slice(_ range: Range<Int>) -> [Float] { [] }
    }
    /// Caso de 26/10: a paragem das fontes nunca voltou e a reunião ficou em `finalizing` para sempre.
    private static func stuckStop() async -> Bool {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fase5-\(UUID())")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            var dependencies = MeetingDependencies()
            dependencies.startIssue = { nil }; dependencies.stopLimit = 0.2
            dependencies.liveTranscription = { false }; dependencies.liveRepliesEnabled = { false }
            dependencies.capture = { _ in StuckCapture() }
            dependencies.transcribe = { _, _, _ in "" }; dependencies.generateNotes = { _, _ in "" }
            let c = MeetingController(store: MeetingStore(inMemory: true), folder: folder,
                dependencies: dependencies, observeSystem: false)
            await c.start()
            guard c.state == .recording, c.capturesMacAudio, let meeting = c.current else { return false }
            var mutes = 0
            let audio = DictationMeetingAudio(active: { c.isActive }, capturing: { c.capturesMacAudio },
                open: {}, close: {}, mute: { mutes += 1 }, restore: {}, meetingMic: nil)
            let finishing = Task { await c.finish() }
            await settle { c.state == .finalizing }
            audio.begin(); audio.muteIfAllowed(); audio.end()
            await finishing.value
            return mutes == 1 && !c.transitioning && meeting.endedAt != nil
        } catch { print("FALHA paragem presa: \(error)"); return false }
    }

    private final class StuckCapture: MeetingCapture {
        var onInterruption: (() -> Void)?
        func start(writer: MeetingAudioWriter) async throws {}
        func stop() async { try? await Task.sleep(nanoseconds: 60_000_000_000) }
    }

    private static func dictation() async -> Bool {
        let s = Settings.shared
        let sounds = s.playSounds, cleanup = s.cleanup, mute = s.muteWhileDictating
        let dictionary = TestOverrides.dictionary
        s.playSounds = false; s.cleanup = .off; s.muteWhileDictating = false; TestOverrides.dictionary = []
        defer { s.playSounds = sounds; s.cleanup = cleanup; s.muteWhileDictating = mute; TestOverrides.dictionary = dictionary }
        var opens = 0, closes = 0
        let audio = DictationMeetingAudio(active: { true }, capturing: { true }, open: { opens += 1 }, close: { closes += 1 },
            mute: {}, restore: {}, meetingMic: nil)
        let recorder = Recorder(); recorder.delayed = true
        let c = DictationController(recorder: recorder, meetingAudio: audio, showOverlay: {}, hideOverlay: {})
        c.begin(mode: .handsFree)
        guard c.phase == .recording(.handsFree) else { return false }
        await settle { recorder.pending.count == 1 }
        c.hotkeyEscape()
        guard c.phase == .idle, opens == 1, closes == 1 else { return false }
        c.begin(mode: .handsFree)
        await settle { recorder.pending.count == 2 }
        recorder.pending.removeFirst().resume()
        await Task.yield()
        guard c.phase == .recording(.handsFree), closes == 1 else { return false }
        recorder.pending.removeFirst().resume()
        c.hotkeyCancel()
        recorder.delayed = false
        c.begin(mode: .handsFree)
        await settle { recorder.starts == 3 }
        // 2 s + reinício + 2 s. Exercita o controlador real e o texto da pílula.
        for _ in 0..<500 {
            if case .failed = c.phase { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        let passed = recorder.starts == 4 && c.phase == .failed("O microfone não está a enviar som. Tenta outra vez.") && opens == closes
        c.cancel()
        return passed
    }
    private static func settle(_ done: () -> Bool) async {
        for _ in 0..<200 { if done() { return }; try? await Task.sleep(nanoseconds: 5_000_000) }
    }
}
