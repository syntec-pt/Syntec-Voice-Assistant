import AVFoundation

/// Captura o microfone e converte para 16 kHz mono Float32 (o formato que o Whisper espera).
@MainActor
protocol DictationRecording: AnyObject {
    var onLevel: ((Float) -> Void)? { get set }
    /// Áudio novo a 16 kHz mono, chamado na thread de áudio (para o texto ao vivo na barra).
    var onSamples: (([Float]) -> Void)? { get set }
    var sampleCount: Int { get }
    func start() async throws
    func stop() -> [Float]
    func slice(_ range: Range<Int>) -> [Float]
}

extension DictationRecording {
    var onSamples: (([Float]) -> Void)? { get { nil } set {} }
}

final class AudioRecorder: DictationRecording {
    nonisolated static let sampleRate: Double = 16_000
    nonisolated init() {}
    private var session: DictationAudioSession?
    var onLevel: ((Float) -> Void)?
    var onSamples: (([Float]) -> Void)?
    var sampleCount: Int { session?.sampleCount ?? 0 }
    func slice(_ range: Range<Int>) -> [Float] { session?.slice(range) ?? [] }

    func start() async throws {
        _ = stop()
        let session = DictationAudioSession(uid: Settings.shared.microphoneUID)
        session.onLevel = onLevel
        session.onSamples = onSamples
        self.session = session
        do {
            try await session.queue.run {
                do { try session.start() }
                catch { session.shutdown(); throw error }
            }
        } catch {
            if self.session === session { self.session = nil }
            retire(session)
            throw error
        }
    }
    func stop() -> [Float] {
        guard let session else { return [] }
        self.session = nil
        let samples = session.snapshotAndClose()
        retire(session)
        return samples
    }
    private func retire(_ session: DictationAudioSession) {
        // Mesmo se o arranque estiver preso, a UI recebe já o áudio disponível.
        Task { try? await session.queue.run(alwaysRun: true) { session.shutdown() } }
    }
}

private final class DictationAudioSession: @unchecked Sendable {
    // Criado e libertado exclusivamente na fila desta sessão.
    private var engine: AVAudioEngine?
    let queue = AudioOperationQueue("ditado.captura")
    private var accepting = true
    private let uid: String
    init(uid: String) { self.uid = uid }
    private var converter: AVAudioConverter?
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: AudioRecorder.sampleRate, channels: 1, interleaved: false)!
    private var samples: [Float] = []
    private let lock = NSLock()
    private(set) var isRunning = false

    /// Nível de 0 a 1, chamado na thread de áudio.
    var onLevel: ((Float) -> Void)?
    var onSamples: (([Float]) -> Void)?

    func start() throws {
        lock.lock(); samples.removeAll(keepingCapacity: true); lock.unlock()
        dispatchPrecondition(condition: .notOnQueue(.main))
        let engine = AVAudioEngine(); self.engine = engine
        let input = engine.inputNode
        try MicrophoneDevices.configure(input, uid: uid)
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0 else { throw NSError(domain: "Audio", code: 1, userInfo: [NSLocalizedDescriptionKey: "Nenhum microfone disponível."]) }
        converter = AVAudioConverter(from: inFormat, to: target)
        input.installTap(onBus: 0, bufferSize: 1024, format: inFormat) { [weak self] buffer, _ in
            self?.process(buffer)
        }
        engine.prepare()
        do { try engine.start() }
        catch {
            input.removeTap(onBus: 0); engine.stop(); converter = nil
            throw error
        }
        isRunning = true
    }

    var sampleCount: Int { lock.lock(); defer { lock.unlock() }; return samples.count }

    /// Cópia de um troço do áudio já gravado (para transcrever enquanto a pessoa ainda fala).
    func slice(_ range: Range<Int>) -> [Float] {
        lock.lock(); defer { lock.unlock() }
        let r = range.clamped(to: 0..<samples.count)
        return Array(samples[r])
    }

    func snapshotAndClose() -> [Float] {
        lock.lock(); defer { lock.unlock() }
        accepting = false
        return samples
    }

    func shutdown() {
        dispatchPrecondition(condition: .notOnQueue(.main))
        if isRunning { engine?.inputNode.removeTap(onBus: 0) }
        engine?.stop(); engine = nil; isRunning = false
    }

    private func process(_ buffer: AVAudioPCMBuffer) {
        if let ch = buffer.floatChannelData?[0] {
            let n = Int(buffer.frameLength)
            var sum: Float = 0
            for i in 0..<n { sum += ch[i] * ch[i] }
            let rms = n > 0 ? sqrt(sum / Float(n)) : 0
            lock.lock(); let active = accepting; lock.unlock()
            if active { onLevel?(min(1, rms * 12)) }
        }
        guard let converter else { return }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let data = out.floatChannelData?[0] else { return }
        let chunk = Array(UnsafeBufferPointer(start: data, count: Int(out.frameLength)))
        lock.lock(); let active = accepting; if active { samples.append(contentsOf: chunk) }; lock.unlock()
        if active { onSamples?(chunk) }
    }
}

enum AudioUtils {
    static func duration(_ samples: [Float]) -> Double { Double(samples.count) / AudioRecorder.sampleRate }

    static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples { sum += s * s }
        return sqrt(sum / Float(samples.count))
    }

    /// WAV PCM 16 bits mono, para as APIs na nuvem.
    static func wavData(_ samples: [Float]) -> Data {
        let rate = UInt32(AudioRecorder.sampleRate)
        var pcm = Data(capacity: samples.count * 2)
        for s in samples {
            var v = Int16(max(-1, min(1, s)) * Float(Int16.max)).littleEndian
            withUnsafeBytes(of: &v) { pcm.append(contentsOf: $0) }
        }
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        d.append("RIFF".data(using: .ascii)!); u32(36 + UInt32(pcm.count))
        d.append("WAVE".data(using: .ascii)!)
        d.append("fmt ".data(using: .ascii)!); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(UInt32(pcm.count))
        d.append(pcm)
        return d
    }

    /// AAC (m4a) a 32 kbps: cerca de 8x menos dados do que WAV, para envios mais rápidos.
    static func m4aData(_ samples: [Float]) -> Data? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sva-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: AudioRecorder.sampleRate,
                                       AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000]
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: AudioRecorder.sampleRate, channels: 1, interleaved: false)!
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return nil }
        buf.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            try file.write(from: buf)
        } catch { return nil }
        return try? Data(contentsOf: url)
    }

    /// Melhor sítio para cortar o áudio: o troço mais silencioso perto do fim.
    static func quietCut(_ samples: [Float], searchLast seconds: Double) -> Int? {
        let win = Int(0.2 * AudioRecorder.sampleRate)
        let start = max(0, samples.count - Int(seconds * AudioRecorder.sampleRate))
        guard samples.count - start > win * 2 else { return nil }
        var best: (idx: Int, rms: Float)? = nil
        var i = start
        while i + win <= samples.count {
            var sum: Float = 0
            for j in i..<(i + win) { sum += samples[j] * samples[j] }
            let r = sqrt(sum / Float(win))
            if best == nil || r < best!.rms { best = (i + win / 2, r) }
            i += win / 2
        }
        guard let best else { return nil }
        // Só corta numa pausa a sério (bem abaixo do nível da fala).
        return best.rms < max(0.004, rms(Array(samples[start...])) * 0.35) ? best.idx : nil
    }

    /// Lê um ficheiro de áudio qualquer e devolve 16 kHz mono (usado no modo de teste).
    static func load(url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: AudioRecorder.sampleRate, channels: 1, interleaved: false)!
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { return [] }
        try file.read(into: inBuf)
        guard let conv = AVAudioConverter(from: file.processingFormat, to: target) else { return [] }
        let cap = AVAudioFrameCount(Double(inBuf.frameLength) * target.sampleRate / file.processingFormat.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: cap) else { return [] }
        var fed = false
        var err: NSError?
        conv.convert(to: out, error: &err) { _, st in
            if fed { st.pointee = .endOfStream; return nil }
            fed = true; st.pointee = .haveData; return inBuf
        }
        if let err { throw err }
        return Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
    }
}
