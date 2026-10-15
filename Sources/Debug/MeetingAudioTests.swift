import AVFoundation
import Foundation
@MainActor
enum MeetingAudioTests {
 static func run() async -> Bool {
  do {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sva-meeting-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    var blocks: [MeetingAudioBlock] = []
    var failures: [String] = []
    let start = ProcessInfo.processInfo.systemUptime
    let writer = MeetingAudioWriter(folder: dir, meetingID: UUID(), source: .system, offset: 0,
      onBlock: { blocks.append($0) }, onFailure: { failures.append($0) })
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    for second in [0, 1, 4] {
      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000)!
      buffer.frameLength = 16_000
      buffer.floatChannelData![0].initialize(repeating: 0.2, count: 16_000)
      writer.accept(buffer, hostTime: AVAudioTime.hostTime(forSeconds: start + Double(second)))
    }
    await writer.finish()
    let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
    let samples = try files.map { try AudioUtils.load(url: $0).count }.sorted()
    let ok = failures.isEmpty && blocks.count == 1 && files.count == 1 && samples == [80_000]
       && abs(blocks[0].end - 5) < 0.1
    print(ok ? "OK: escrita WAV, salto de 2 s compensado com zeros e cauda drenada" : "FALHA: \(failures) \(samples) \(blocks)")
    return await startup(folder: dir) && ok
  } catch {
    print("FALHA escrita de áudio: \(error)")
    return false
  }
 }
 private static func startup(folder: URL) async -> Bool {
    var blocks: [MeetingAudioBlock] = [], failures: [String] = []
    let writer = MeetingAudioWriter(folder: folder, meetingID: UUID(), source: .microphone, offset: 0,
        onBlock: { blocks.append($0) }, onFailure: { failures.append($0) })
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
    let start = ProcessInfo.processInfo.systemUptime
    var offset = 0.0, nextJump = 0.5
    let count = Int(12 * 48_000 / 1024)
    for n in 0..<count {
        let voiceTime = Double(n * 1024) / 48_000
        if voiceTime >= nextJump { offset += 0.3; nextJump += 0.5 }
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
        buffer.frameLength = 1024
        for i in 0..<1024 { buffer.floatChannelData![0][i] = Float(sin(Double(n * 1024 + i) * 2 * .pi * 220 / 48_000)) * 0.2 }
        writer.accept(buffer, hostTime: AVAudioTime.hostTime(forSeconds: start + voiceTime + offset))
        // Dá tempo à fila sem chamar finish, que fecharia a cauda artificialmente.
        if n % 16 == 0 { try? await Task.sleep(nanoseconds: 10_000_000) }
    }
    await writer.finish()
    let duration = blocks.first.map { $0.end - $0.start } ?? 0
    let ok = failures.isEmpty && blocks.count == 1 && duration > 8 && abs(duration - (Double(count * 1024) / 48_000 + offset)) < 0.02
    print("\(ok ? "OK" : "FALHA") arranque 48 kHz, 1024 amostras, saltos +0,3 s: \(blocks.count) bloco(s), \(duration) s, falhas \(failures)")
    return ok
 }

}
