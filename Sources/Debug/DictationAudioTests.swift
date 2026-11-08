import Foundation

@MainActor
enum DictationAudioTests {
    static func run() async -> Bool {
        var ok = true
        func check(_ condition: Bool, _ name: String) {
            print("\(condition ? "OK" : "FALHA") ditado: \(name)"); ok = ok && condition
        }
        check(["", "...", "123", "🎙️"].allSatisfy { !LiveText.hasLetters($0) } &&
              LiveText.hasLetters("É às 15h?") && LiveText.hasLetters("How much?"), "texto ao vivo: letras e controlos negativos")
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
            check(independent, "outra captura arranca com fila presa")
        } catch { check(false, "fila independente") }
        gate.signal()
        try? await Task.sleep(nanoseconds: 30_000_000)
        check(await microphoneCoordinator(), "coordenação real sem AX: repetição, fim atrasado e estado prévio")
        check(await dictation(), "ciclo real: Esc no arranque, resultado atrasado e zero amostras")
        check(audioGuard(), "som: preferência, início e fim idempotentes")
        check(archive(), "áudios antigos expiram sem abrir os dados de reuniões")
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
    private static func dictation() async -> Bool {
        let s = Settings.shared
        let sounds = s.playSounds, cleanup = s.cleanup, mute = s.muteWhileDictating
        let dictionary = TestOverrides.dictionary
        s.playSounds = false; s.cleanup = .off; s.muteWhileDictating = false; TestOverrides.dictionary = []
        defer { s.playSounds = sounds; s.cleanup = cleanup; s.muteWhileDictating = mute; TestOverrides.dictionary = dictionary }
        var restores = 0
        let audio = DictationAudioGuard(mute: {}, restore: { restores += 1 }, meetingMic: nil)
        let recorder = Recorder(); recorder.delayed = true
        let c = DictationController(recorder: recorder, audioGuard: audio, showOverlay: {}, hideOverlay: {})
        c.begin(mode: .handsFree)
        guard c.phase == .recording(.handsFree) else { return false }
        await settle { recorder.pending.count == 1 }
        c.hotkeyEscape()
        guard c.phase == .idle, restores == 1 else { return false }
        c.begin(mode: .handsFree)
        await settle { recorder.pending.count == 2 }
        recorder.pending.removeFirst().resume()
        await Task.yield()
        guard c.phase == .recording(.handsFree), restores == 1 else { return false }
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
        let passed = recorder.starts == 4 && c.phase == .failed("O microfone não está a enviar som. Tenta outra vez.") && restores == 3
        c.cancel()
        return passed
    }
    private static func audioGuard() -> Bool {
        let s = Settings.shared, saved = Settings.shared.muteWhileDictating
        defer { s.muteWhileDictating = saved }
        var mutes = 0, restores = 0
        let audio = DictationAudioGuard(mute: { mutes += 1 }, restore: { restores += 1 }, meetingMic: nil)
        s.muteWhileDictating = true
        audio.muteIfAllowed(); audio.end()
        guard mutes == 0, restores == 0 else { return false }
        audio.begin(); audio.begin(); audio.muteIfAllowed(); audio.end(); audio.end()
        guard mutes == 1, restores == 1 else { return false }
        s.muteWhileDictating = false
        audio.begin(); audio.muteIfAllowed(); audio.end()
        guard mutes == 1, restores == 2 else { return false }
        s.muteWhileDictating = true
        audio.begin(); audio.muteIfAllowed(); audio.end()
        return mutes == 2 && restores == 3
    }

    private static func archive() -> Bool {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ditado-audios-\(UUID())")
        let folder = root.appendingPathComponent("Audios")
        let saved = Settings.shared.audioRetentionHours
        Settings.shared.audioRetentionHours = 24
        defer { Settings.shared.audioRetentionHours = saved; try? fm.removeItem(at: root) }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let store = root.appendingPathComponent("reunioes.store")
            let live = root.appendingPathComponent("reunioes-ao-vivo")
            try Data("dados antigos".utf8).write(to: store)
            try fm.createDirectory(at: live, withIntermediateDirectories: true)
            let transcript = live.appendingPathComponent("antiga.tsv")
            try Data("texto antigo".utf8).write(to: transcript)
            let names = ["reuniao_antiga.wav", "ditado_antigo.m4a"]
            for name in names { try Data().write(to: folder.appendingPathComponent(name)) }
            AudioArchive.prune(folder: folder, now: Date().addingTimeInterval(23 * 3600))
            guard names.allSatisfy({ fm.fileExists(atPath: folder.appendingPathComponent($0).path) }) else { return false }
            AudioArchive.prune(folder: folder, now: Date().addingTimeInterval(25 * 3600))
            let stored = try Data(contentsOf: store), transcribed = try Data(contentsOf: transcript)
            return names.allSatisfy({ !fm.fileExists(atPath: folder.appendingPathComponent($0).path) }) &&
                stored == Data("dados antigos".utf8) && transcribed == Data("texto antigo".utf8)
        } catch { print("FALHA arquivo de áudio: \(error)"); return false }
    }

    private static func settle(_ done: () -> Bool) async {
        for _ in 0..<200 { if done() { return }; try? await Task.sleep(nanoseconds: 5_000_000) }
    }
}
