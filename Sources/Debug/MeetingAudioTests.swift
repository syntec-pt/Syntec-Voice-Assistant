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
    let ok = failures.isEmpty && blocks.count == 2 && files.count == 2 && samples == [16_000, 32_000]
       && blocks[0].filename != blocks[1].filename && abs(blocks[1].start - 4) < 0.1
    print(ok ? "OK: escrita WAV, cauda drenada, pausa temporal preservada e nomes sem colisão" : "FALHA: \(failures) \(samples) \(blocks)")
    return ok
  } catch {
    print("FALHA escrita de áudio: \(error)")
    return false
  }
 }
}
