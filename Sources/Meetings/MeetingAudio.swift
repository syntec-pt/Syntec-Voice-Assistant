import AVFoundation
import CoreAudio
import Foundation

struct MeetingAudioBlock {
    let source: MeetingSource
    let start: Double
    let end: Double
    let filename: String
    var hasSpeech: Bool = true
}

/// A callback só copia PCM para uma fila limitada. Conversão, cortes e disco correm na fila de trabalho.
final class MeetingAudioWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "agency.syntec.meeting.writer")
    private let slots = DispatchSemaphore(value: 64)
    private let overflowNotice = DispatchSemaphore(value: 1)
    private var chunker = MeetingChunker(firstBlock: true)
    private var hasWrittenBlock = false
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private let folder: URL
    private let meetingID: UUID
    private let source: MeetingSource
    private let origin: Double
    private var blockOffset = 0.0
    private var expectedTime: Double?
    private let onBlock: (MeetingAudioBlock) -> Void
    private let onFailure: (String) -> Void
    private var failed = false
    private let acceptanceLock = NSLock()
    private var accepting = true
    private let onMeter: (Float, Double, Bool) -> Void
    /// PCM a 16 kHz mono para a transcrição ao vivo. Definido antes de a captura arrancar.
    var onPCM: (([Float]) -> Void)?
    private var meterPeak: Float = 0
    private var meterSeconds = 0.0
    private var meterZero = true

    init(folder: URL, meetingID: UUID, source: MeetingSource, offset: Double, firstBlock: Bool = true,
         onBlock: @escaping (MeetingAudioBlock) -> Void, onFailure: @escaping (String) -> Void,
         onMeter: @escaping (Float, Double, Bool) -> Void = { _, _, _ in }) {
        chunker = MeetingChunker(firstBlock: firstBlock); hasWrittenBlock = !firstBlock
        self.folder = folder; self.source = source
        origin = ProcessInfo.processInfo.systemUptime - offset
        self.meetingID = meetingID
        self.onBlock = onBlock; self.onFailure = onFailure; self.onMeter = onMeter
    }

    func accept(_ buffer: AVAudioPCMBuffer, hostTime: UInt64? = nil) {
        acceptanceLock.lock(); defer { acceptanceLock.unlock() }
        guard accepting else { return }
        let time = (hostTime.map { AVAudioTime.seconds(forHostTime: $0) } ?? ProcessInfo.processInfo.systemUptime) - origin
        guard slots.wait(timeout: .now()) == .success else {
            // A fila é limitada mesmo se o disco bloquear. Nunca esconder uma lacuna de áudio.
            if overflowNotice.wait(timeout: .now()) == .success {
                DispatchQueue.main.async { self.onFailure("A gravação não acompanhou o áudio de \(self.source.label).") }
            }
            return
        }
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else {
            slots.signal()
            if overflowNotice.wait(timeout: .now()) == .success {
                DispatchQueue.main.async { self.onFailure("Não foi possível reservar memória para o áudio.") }
            }
            return
        }
        copy.frameLength = buffer.frameLength
        let src = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
        let dst = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (from, to) in zip(src, dst) {
            if let a = from.mData, let b = to.mData { memcpy(b, a, Int(from.mDataByteSize)) }
        }
        queue.async {
            defer { self.slots.signal() }
            guard !self.failed else { return }
            self.convert(copy, at: time)
        }
    }

    private func convert(_ buffer: AVAudioPCMBuffer, at time: Double) {
        let delta = expectedTime.map { time - $0 } ?? 0
        // Subamostras resultam da precisão dos relógios, não de lacunas reais.
        let jump = abs(delta) >= 1 / 16_000.0 ? MeetingAudioTiming.jump(delta) : .none
        if jump != .none { MeetingAudioJumpLog.record(source: source, seconds: delta) }
        let restart = expectedTime == nil || inputFormat != buffer.format || jump == .restart
        if restart {
            if let piece = chunker.finish() { write(piece) }
            chunker = MeetingChunker(firstBlock: !hasWrittenBlock)
            blockOffset = max(0, time)
            inputFormat = buffer.format
            converter = AVAudioConverter(from: buffer.format, to: target)
        } else if case .pad(let count) = jump, count > 0 {
            let zeros = [Float](repeating: 0, count: count)
            onPCM?(zeros)
            for piece in chunker.append(zeros, allowsSilenceCut: false) { write(piece) }
        }
        let duration = Double(buffer.frameLength) / buffer.format.sampleRate
        // Um recuo curto não recua a linha temporal nem descarta o buffer.
        expectedTime = (restart ? time : max(time, expectedTime ?? time)) + duration
        guard let converter,
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * 16_000 / buffer.format.sampleRate) + 64) else {
            fail("Não foi possível converter o áudio de \(source.label)."); return
        }
        var fed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true; status.pointee = .haveData; return buffer
        }
        if let error { fail(error.localizedDescription); return }
        guard let samples = output.floatChannelData?[0] else { return }
        let pcm = Array(UnsafeBufferPointer(start: samples, count: Int(output.frameLength)))
        onPCM?(pcm)
        // O nível sai no máximo 10 vezes por segundo: cada envio redesenha a janela e a pílula.
        meterPeak = max(meterPeak, AudioUtils.rms(pcm)); meterSeconds += Double(pcm.count) / 16_000
        meterZero = meterZero && pcm.allSatisfy { $0 == 0 }
        if meterSeconds >= 0.1 {
            let (rms, duration, zero) = (meterPeak, meterSeconds, meterZero)
            meterPeak = 0; meterSeconds = 0; meterZero = true
            DispatchQueue.main.async { self.onMeter(rms, duration, zero) }
        }
        for piece in chunker.append(pcm) { write(piece) }
    }

    private func write(_ piece: MeetingChunker.Piece) {
        guard !failed else { return }
        hasWrittenBlock = true
        let start = blockOffset + Double(piece.start) / 16_000
        let end = start + Double(piece.samples.count) / 16_000
        let filename = MeetingAudioName.make(meetingID: meetingID, source: source, start: start, end: end)
        do {
            try AudioUtils.wavData(piece.samples).write(to: folder.appendingPathComponent(filename), options: .atomic)
            let block = MeetingAudioBlock(source: source, start: start, end: start + Double(piece.samples.count) / 16_000, filename: filename,
                hasSpeech: MeetingVoice.seconds(piece.samples) >= MeetingVoice.minimumSeconds)
            DispatchQueue.main.async { self.onBlock(block) }
        } catch { fail("Falhou a escrita do áudio de \(source.label): \(error.localizedDescription)") }
    }

    private func fail(_ message: String) {
        guard !failed else { return }; failed = true
        DispatchQueue.main.async { self.onFailure(message) }
    }

    func seal() { acceptanceLock.lock(); accepting = false; acceptanceLock.unlock() }

    /// Chamado depois de desligar a fonte. A continuação fica atrás de todos os blocos no MainActor.
    func finish() async {
        await withCheckedContinuation { continuation in
            acceptanceLock.lock()
            queue.async {
                if let piece = self.chunker.finish() { self.write(piece) }
                DispatchQueue.main.async { continuation.resume() }
            }
            acceptanceLock.unlock()
        }
    }
}

/// Uma fila por processo garante o limite por fonte também durante a troca de writer.
private enum MeetingAudioJumpLog {
    private static let queue = DispatchQueue(label: "agency.syntec.meeting.jumps")
    private static var pending: [MeetingSource: (count: Int, seconds: Double)] = [:]
    private static var last: [MeetingSource: Double] = [:]
    private static var scheduled = Set<MeetingSource>()

    static func record(source: MeetingSource, seconds: Double) {
        queue.async {
            let count = (pending[source]?.count ?? 0) + 1
            pending[source] = (count, seconds)
            guard scheduled.insert(source).inserted else { return }
            let delay = max(0, 1 - (ProcessInfo.processInfo.systemUptime - (last[source] ?? 0)))
            queue.asyncAfter(deadline: .now() + delay) {
                guard let value = pending.removeValue(forKey: source) else { return }
                let label = source == .microphone ? "microfone" : "som do Mac"
                DiagLog.write(String(format: "reunião: %@ salto %+.2f s (x%d)", label, value.seconds, value.count))
                last[source] = ProcessInfo.processInfo.systemUptime
                scheduled.remove(source)
            }
        }
    }
}

@MainActor
protocol MeetingCapture: AnyObject {
    var onInterruption: (() -> Void)? { get set }
    func start(writer: MeetingAudioWriter) async throws
    func stop() async
}

private final class MeetingMicrophoneDriver {
    let uid: String
    init(uid: String) { self.uid = uid }
    private lazy var engine = AVAudioEngine()
    private var installed = false
    private var observer: NSObjectProtocol?
    var onInterruption: (() -> Void)?
    func start(writer: MeetingAudioWriter) throws {
        dispatchPrecondition(condition: .notOnQueue(.main))
        let node = engine.inputNode
        try MicrophoneDevices.configure(node, uid: uid)
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { throw EngineError("Nenhum microfone disponível.") }
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, time in
            writer.accept(buffer, hostTime: time.isHostTimeValid ? time.hostTime : nil)
        }
        installed = true
        do {
            engine.prepare(); try engine.start()
            observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                object: engine, queue: .main) { [weak self] _ in self?.onInterruption?() }
        }
        catch { stop(); throw error }
    }
    func stop() {
        dispatchPrecondition(condition: .notOnQueue(.main))
        if let observer { NotificationCenter.default.removeObserver(observer); self.observer = nil }
        if installed { engine.inputNode.removeTap(onBus: 0); installed = false }
        engine.stop()
    }
}

/// Tap privado e sem silenciar a saída. O agregado contém apenas o tap, nunca mistura o microfone.
@available(macOS 14.2, *)
private final class MeetingSystemDriver {
    var onInterruption: (() -> Void)?
    private var tap: AudioObjectID = 0
    private var device: AudioObjectID = 0
    private var proc: AudioDeviceIOProcID?

    func start(writer: MeetingAudioWriter) throws {
        dispatchPrecondition(condition: .notOnQueue(.main))
        do {
            let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
            description.name = "Reunião Syntec"
            description.isPrivate = true
            description.muteBehavior = .unmuted
            try check(AudioHardwareCreateProcessTap(description, &tap), "criar a captura do som do Mac")
            var asbd = AudioStreamBasicDescription()
            var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try check(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &asbd), "ler o formato do som do Mac")
            guard let format = AVAudioFormat(streamDescription: &asbd), asbd.mFormatID == kAudioFormatLinearPCM else {
                throw EngineError("O formato do som do Mac não é PCM.")
            }
            let config: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Reunião Syntec",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString,
                                                  kAudioSubTapDriftCompensationKey: true]]
            ]
            try check(AudioHardwareCreateAggregateDevice(config as CFDictionary, &device), "criar o dispositivo de captura")
            try check(AudioDeviceCreateIOProcIDWithBlock(&proc, device, nil) { _, input, timestamp, _, _ in
                let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
                guard let first = buffers.first, asbd.mBytesPerFrame > 0 else { return }
                let frames = AVAudioFrameCount(first.mDataByteSize / asbd.mBytesPerFrame)
                guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
                buffer.frameLength = frames
                let destination = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
                guard buffers.count == destination.count else { return }
                for (from, to) in zip(buffers, destination) {
                    guard from.mDataByteSize <= to.mDataByteSize else { return }
                    if let a = from.mData, let b = to.mData { memcpy(b, a, Int(from.mDataByteSize)) }
                }
                writer.accept(buffer, hostTime: timestamp.pointee.mFlags.contains(.hostTimeValid) ? timestamp.pointee.mHostTime : nil)
            }, "ligar a captura do som do Mac")
            try check(AudioDeviceStart(device, proc), "iniciar a captura do som do Mac")
        } catch { stop(); throw error }
    }
    func stop() {
        dispatchPrecondition(condition: .notOnQueue(.main))
        if let proc { AudioDeviceStop(device, proc); AudioDeviceDestroyIOProcID(device, proc) }
        proc = nil
        if device != 0 { AudioHardwareDestroyAggregateDevice(device); device = 0 }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap); tap = 0 }
    }
    private func check(_ status: OSStatus, _ action: String) throws {
        guard status == noErr else { throw EngineError("Não foi possível \(action) (\(status)). Verifica a autorização de gravação de áudio do sistema nas Definições do Sistema.") }
    }

}

/// Apenas a fila da captura lê e escreve o conteúdo desta caixa.
private final class MeetingCaptureStorage<Driver>: @unchecked Sendable { var driver: Driver? }

/// Cada instância tem a sua fila. Uma retoma cria outra instância se a anterior se perder.
final class MeetingMicrophoneCapture: MeetingCapture {
    var onInterruption: (() -> Void)?
    private let lane = AudioOperationQueue("reunião.microfone")
    private let storage = MeetingCaptureStorage<MeetingMicrophoneDriver>()
    func start(writer: MeetingAudioWriter) async throws {
        let uid = Settings.shared.microphoneUID, interruption = onInterruption
        try await lane.run { [storage] in
            let driver = MeetingMicrophoneDriver(uid: uid); storage.driver = driver
            driver.onInterruption = interruption
            do { try driver.start(writer: writer) }
            catch { driver.stop(); storage.driver = nil; throw error }
        }
    }
    func stop() async {
        try? await lane.run(alwaysRun: true) { [storage] in storage.driver?.stop(); storage.driver = nil }
    }
}

@available(macOS 14.2, *)
final class MeetingSystemCapture: MeetingCapture {
    var onInterruption: (() -> Void)?
    private let lane = AudioOperationQueue("reunião.som-mac")
    private let storage = MeetingCaptureStorage<MeetingSystemDriver>()
    func start(writer: MeetingAudioWriter) async throws {
        try await lane.run { [storage] in
            let driver = MeetingSystemDriver(); storage.driver = driver
            do { try driver.start(writer: writer) }
            catch { driver.stop(); storage.driver = nil; throw error }
        }
    }
    func stop() async {
        try? await lane.run(alwaysRun: true) { [storage] in storage.driver?.stop(); storage.driver = nil }
    }
}
