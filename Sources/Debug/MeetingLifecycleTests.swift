import AVFoundation
import Foundation
import SwiftData

final class MeetingFakeCapture: MeetingCapture {
    var onInterruption: (() -> Void)?
    private(set) var writer: MeetingAudioWriter?
    private let onStart: () throws -> Void
    private let onStop: () -> Void
    init(start: @escaping () throws -> Void, stop: @escaping () -> Void) { onStart = start; onStop = stop }
    func start(writer: MeetingAudioWriter) async throws { self.writer = writer; try onStart() }
    func stop() async { onStop() }
}

@MainActor
enum MeetingLifecycleTests {
    static func run() async -> Bool {
        var ok = true
        func check(_ condition: Bool, _ title: String) {
            print("\(condition ? "OK" : "FALHA") \(title)"); ok = ok && condition
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sva-fase2-\(UUID())")
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        catch { print("FALHA pasta de testes: \(error)"); return false }
        defer { try? FileManager.default.removeItem(at: folder) }
        check(await silence(folder: folder), "silêncio normal do som do Mac")
        var now = Date(timeIntervalSince1970: 1_000)
        var starts: [MeetingSource: Int] = [:]
        var failures = 0
        var calls: [Int: Int] = [:]
        var language: DictationLanguage?
        var terms: [String] = []
        var dependencies = MeetingDependencies()
        dependencies.liveTranscription = { false }
        dependencies.liveRepliesEnabled = { false }
        dependencies.now = { now }
        dependencies.wait = { seconds in now = now.addingTimeInterval(seconds); await Task.yield() }
        dependencies.startIssue = { nil }
        dependencies.language = { .ptPT }
        dependencies.vocabulary = { ["Syntec", "Rodrigo"] }
        dependencies.capture = { source in
            let capture = MeetingFakeCapture(start: {
                starts[source, default: 0] += 1
                if source == .microphone, failures > 0 { failures -= 1; throw EngineError("microfone indisponível") }
            }, stop: {})
            return capture
        }
        dependencies.transcribe = { samples, lang, vocabulary in
            language = lang; terms = vocabulary
            let key = Int((samples[0] * 10).rounded())
            calls[key, default: 0] += 1
            return "Bloco \(key)"
        }
        let store = MeetingStore(inMemory: true)
        let controller = MeetingController(store: store, folder: folder, dependencies: dependencies, observeSystem: false)
        await controller.start()
        check(controller.state == .recording && starts[.microphone] == 1 && starts[.system] == 1, "capturas falsas arrancam")
        now = now.addingTimeInterval(10)
        await controller.willSleep()
        check(controller.state == .resuming && controller.isActive, "repouso mantém a reunião ativa e prepara retoma")
        now = now.addingTimeInterval(10)
        await controller.didWake()
        do {
            let gaps = try store.gaps(controller.current!.id)
            check(controller.state == .recording && starts[.microphone] == 2 && starts[.system] == 2,
                  "acordar volta a arrancar as duas fontes")
            check(gaps.count == 1 && gaps[0].reason == "Mac em repouso" && gaps[0].end != nil && gaps[0].start < gaps[0].end!,
                  "intervalo de repouso aberto e fechado")
            controller.microphoneConfigurationChanged()
            await settle { controller.state == .recording && starts[.microphone] == 3 }
            check(starts[.microphone] == 3 && starts[.system] == 2, "troca reinicia apenas o microfone com nova captura")
            let changed = try store.gaps(controller.current!.id).filter { $0.reason == "Troca de microfone" }
            check(changed.count == 1 && changed[0].source == "microphone" && changed[0].end != nil,
                  "troca tem intervalo apenas do microfone")
            failures = 3
            controller.microphoneConfigurationChanged()
            await settle { controller.state == .interrupted }
            check(controller.state == .interrupted && starts[.microphone] == 6 && starts[.system] == 2,
                  "três falhas consecutivas interrompem")

            // Uma loja distinta e um WAV órfão, sem usar capturas, Keychain ou fornecedores reais.
            let recoveryStore = MeetingStore(inMemory: true)
            let meeting = Meeting(); meeting.state = "recording"; recoveryStore.context.insert(meeting)
            func block(_ key: Int, start: Double, voice: Double = 2) throws -> MeetingAudioBlock {
                let filename = MeetingAudioName.make(meetingID: meeting.id, source: .microphone, start: start, end: start + 20)
                let pcm = [Float](repeating: Float(key) / 10, count: Int(voice * 16_000)) + [Float](repeating: 0, count: 16_000)
                try AudioUtils.wavData(pcm).write(to: folder.appendingPathComponent(filename))
                return MeetingAudioBlock(source: .microphone, start: start, end: start + 20, filename: filename)
            }
            let first = try block(1, start: 0), second = try block(2, start: 20)
            let orphan = try block(3, start: 40.125)
            let a = try recoveryStore.index(first, meetingID: meeting.id); a.status = "processing"
            _ = try recoveryStore.index(second, meetingID: meeting.id)
            try recoveryStore.save()
            let recovery = MeetingController(store: recoveryStore, folder: folder, dependencies: dependencies, observeSystem: false)
            await recovery.recover()
            await settle { (try? recoveryStore.segments(meeting.id).allSatisfy { $0.status == "done" }) == true }
            await recovery.recover()
            let parts = try recoveryStore.segments(meeting.id)
            check(meeting.state == "interrupted" && parts.count == 3 && parts.allSatisfy { $0.status == "done" },
                  "reabrir transcreve processing, pending e órfão uma só vez")
            check(parts.first(where: { $0.audioFile == orphan.filename })?.start == 40.125 && parts.last?.number == 3,
                  "órfão recupera tempos e continua numeração da loja")
            check((try recoveryStore.generated(meeting.id)).isEmpty && meeting.issue == "Recuperada: 3 blocos transcritos",
                  "recuperação informa contagem sem gerar resumo")
            check(language == .ptPT && terms == ["Syntec", "Rodrigo"], "transcritor recebe língua e dicionário injetados")
            recovery.receive(first, meeting: meeting)
            check((try recoveryStore.segments(meeting.id)).count == 3 && calls[1] == 1,
                  "receber o mesmo audioFile não duplica nem reenvia done")
            let short = try block(4, start: 60, voice: 0.3), long = try block(5, start: 80)
            recovery.receive(short, meeting: meeting); recovery.receive(long, meeting: meeting)
            await settle { (try? recoveryStore.segments(meeting.id).allSatisfy { $0.status == "done" }) == true }
            check(calls[4] == nil && calls[5] == 1, "voz de 0,3 s não chega à nuvem; 2 s chegam")
            check((try recoveryStore.segments(meeting.id)).first(where: { $0.audioFile == short.filename })?.failure == "sem fala",
                  "bloco sem fala fica done com motivo")

            let netStore = MeetingStore(inMemory: true)
            netStore.context.insert(meetingCopy(id: meeting.id))
            for piece in [first, second, orphan] { try netStore.index(piece, meetingID: meeting.id) }
            var netCalls: [Int: Int] = [:]
            var networkController: MeetingController?
            var networkDependencies = dependencies
            networkDependencies.transcribe = { samples, _, _ in
                let key = Int((samples[0] * 10).rounded()); netCalls[key, default: 0] += 1
                if key == 7 { throw EngineError("resposta inválida") }
                if key == 2 && netCalls[key] == 1 {
                    networkController?.networkChanged(false)
                    throw URLError(.notConnectedToInternet)
                }
                return "Transcrito"
            }
            let net = MeetingController(store: netStore, folder: folder, dependencies: networkDependencies, observeSystem: false)
            networkController = net
            net.networkChanged(false)
            await net.recover()
            await Task.yield()
            check(try netCalls.isEmpty && netStore.segments(meeting.id).allSatisfy { $0.attempts == 0 },
                  "rede desligada mantém pending sem tentativas")
            net.networkChanged(true)
            await settle { netCalls[2] == 1 }
            await settle { (try? netStore.segments(meeting.id).contains { $0.status == "processing" }) == false }
            check((try netStore.segments(meeting.id)).first(where: { $0.audioFile == second.filename })?.status == "pending",
                  "erro de rede não passa a failed")
            net.networkChanged(true)
            await settle { (try? netStore.segments(meeting.id).allSatisfy { $0.status == "done" }) == true }
            check(netCalls[1] == 1 && netCalls[2] == 2 && netCalls[3] == 1, "rede repete só o bloco 2: chamadas 1, 2, 1")

            // Repetir uma falha de uma reunião que não é a atual.
            let retryPiece = try block(6, start: 100)
            let bad = try netStore.index(retryPiece, meetingID: meeting.id)
            bad.status = "failed"; bad.attempts = 3; try netStore.save()
            net.retry(bad)
            await settle { bad.status == "done" }
            check(net.current == nil && bad.status == "done" && netCalls[6] == 1, "repetição funciona fora da reunião atual")

            let rejected = try block(7, start: 110)
            net.receive(rejected, meeting: meeting)
            await settle { (try? netStore.segments(meeting.id).first { $0.audioFile == rejected.filename }?.status) == "failed" }
            check(try netCalls[7] == 3 && netStore.segments(meeting.id).first(where: { $0.audioFile == rejected.filename })?.attempts == 3,
                  "erro sem relação com rede falha após três tentativas")
            let pendingName = MeetingAudioName.make(meetingID: meeting.id, source: .system, start: 120, end: 140)
            try AudioUtils.wavData([0, 0]).write(to: folder.appendingPathComponent(pendingName))
            try recoveryStore.index(MeetingAudioBlock(source: .system, start: 120, end: 140, filename: pendingName), meetingID: meeting.id)
            let future = Date().addingTimeInterval(Double(max(1, Settings.shared.audioRetentionHours) + 1) * 3600)
            AudioArchive.prune(folder: folder, store: recoveryStore, now: future)
            check(FileManager.default.fileExists(atPath: folder.appendingPathComponent(pendingName).path)
                  && !FileManager.default.fileExists(atPath: folder.appendingPathComponent(first.filename).path),
                  "limpeza protege pending e remove done antigo")
        } catch { check(false, "teste de ciclo de vida: \(error)") }
        check(await MeetingDictationTests.run(folder: folder), "ditado durante a reunião e exclusão de blocos")
        check(await migration(folder: folder), "loja da fase 1 abre com MeetingGap sem perder entidades")
        return ok
    }
    static func silence(folder: URL) async -> Bool {
        var starts: [MeetingSource: Int] = [:]
        var captures: [MeetingSource: MeetingFakeCapture] = [:]
        var dependencies = MeetingDependencies()
        dependencies.liveTranscription = { false }; dependencies.liveRepliesEnabled = { false }
        dependencies.startIssue = { nil }
        dependencies.transcribe = { _, _, _ in "Sinal de teste" }
        dependencies.capture = { source in
            let capture = MeetingFakeCapture(start: { starts[source, default: 0] += 1 }, stop: {})
            captures[source] = capture; return capture
        }
        let store = MeetingStore(inMemory: true)
        let controller = MeetingController(store: store, folder: folder, dependencies: dependencies, observeSystem: false)
        await controller.start()
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let start = ProcessInfo.processInfo.systemUptime
        func send(_ value: Float, second: Int) {
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000)!
            buffer.frameLength = 16_000
            buffer.floatChannelData![0].initialize(repeating: value, count: 16_000)
            captures[.system]?.writer?.accept(buffer, hostTime: AVAudioTime.hostTime(forSeconds: start + Double(second)))
        }
        for second in 0..<20 { send(0, second: second) }
        await captures[.system]?.writer?.finish()
        let silent = starts[.system] == 1 && starts[.microphone] == 1 && controller.state == .recording
            && controller.issue.isEmpty && controller.current?.issue == ""
            && controller.sourceStatus[.system] == "Sem som até agora"
            && (try? store.gaps(controller.current!.id).isEmpty) == true
        print("\(silent ? "OK" : "FALHA") 20 s de zeros não reiniciam, não abrem intervalos nem escrevem issue")
        send(0.1, second: 20)
        await captures[.system]?.writer?.finish()
        let signal = controller.sourceStatus[.system] == "A captar" && controller.issue.isEmpty
        print("\(signal ? "OK" : "FALHA") primeiro sinal repõe A captar")
        send(0, second: 21)
        await captures[.system]?.writer?.finish()
        let later = controller.sourceStatus[.system] == "A captar" && starts[.system] == 1
        print("\(later ? "OK" : "FALHA") silêncio depois do primeiro sinal mantém A captar")
        await controller.pause()
        return silent && signal && later
    }
    private static func meetingCopy(id: UUID) -> Meeting { let m = Meeting(); m.id = id; m.state = "interrupted"; return m }
    private static func settle(_ done: () -> Bool) async {
        for _ in 0..<500 {
            if done() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }
    private static func migration(folder: URL) async -> Bool {
        let url = folder.appendingPathComponent("fase1.store"), id = UUID()
        do {
            try autoreleasepool {
                let legacy = try ModelContainer(for: Meeting.self, MeetingSegment.self, MeetingHumanNotes.self,
                    MeetingGeneratedNotes.self, configurations: ModelConfiguration(url: url))
                let meeting = meetingCopy(id: id); meeting.title = "Preservada"
                legacy.mainContext.insert(meeting)
                let note = MeetingHumanNotes(meetingID: id); note.text = "Não substituir"
                legacy.mainContext.insert(note)
                legacy.mainContext.insert(MeetingSegment(meetingID: id, number: 4, source: .system, start: 0, end: 20, audioFile: "antigo.wav"))
                legacy.mainContext.insert(MeetingGeneratedNotes(meetingID: id, text: "Resumo antigo", costUSD: 0, seconds: 1))
                try legacy.mainContext.save()
            }
            let upgraded = MeetingStore(url: url)
            upgraded.context.insert(MeetingGap(meetingID: id, source: "all", start: 20, end: 30, reason: "Mac em repouso"))
            try upgraded.save()
            return try upgraded.meetings().first?.title == "Preservada" && upgraded.notes(id)?.text == "Não substituir"
                && upgraded.segments(id).count == 1 && upgraded.generated(id).count == 1 && upgraded.gaps(id).count == 1
        } catch { print("FALHA migração: \(error)"); return false }
    }
}
