import Foundation

@MainActor
enum MeetingDictationTests {
    private final class Recorder: DictationRecording {
        var onLevel: ((Float) -> Void)?
        var sampleCount: Int { 0 }
        var starts = 0
        func start() async throws { starts += 1 }
        func stop() -> [Float] { [] }
        func slice(_ range: Range<Int>) -> [Float] { [] }
    }
    private static func beginDictation(audio: DictationMeetingAudio) async -> Bool {
        let s = Settings.shared
        let sounds = s.playSounds, cleanup = s.cleanup, dictionary = TestOverrides.dictionary
        s.playSounds = false; s.cleanup = .off; TestOverrides.dictionary = []
        defer { s.playSounds = sounds; s.cleanup = cleanup; TestOverrides.dictionary = dictionary }
        let recorder = Recorder()
        let dictation = DictationController(recorder: recorder, meetingAudio: audio, showOverlay: {}, hideOverlay: {})
        dictation.begin(mode: .handsFree)
        await settle { recorder.starts == 1 }
        let recording = dictation.phase == .recording(.handsFree) && recorder.starts == 1
        dictation.finish()
        return recording && dictation.phase == .idle
    }

    static func run(folder: URL) async -> Bool {
        do {
            let shared = DictationController.shared, phase = DictationController.shared.phase
            shared.setPhaseForSnapshot(.recording(.handsFree))
            let blocked = MeetingController(store: MeetingStore(inMemory: true), folder: folder, observeSystem: false)
            await blocked.start()
            shared.setPhaseForSnapshot(phase)
            guard blocked.current == nil, blocked.issue == "Termina o ditado antes de iniciar uma reunião." else { return false }
            let store = MeetingStore(inMemory: true)
            var now = Date(timeIntervalSince1970: 1_000)
            var calls = 0, starts = 0, stops = 0, mutes = 0
            var dependencies = MeetingDependencies()
            dependencies.liveTranscription = { false }; dependencies.startIssue = { nil }
            dependencies.liveRepliesEnabled = { false }
            dependencies.now = { now }
            dependencies.capture = { _ in MeetingFakeCapture(start: { starts += 1 }, stop: { stops += 1 }) }
            dependencies.transcribe = { _, _, _ in calls += 1; return "Fala gravada durante a reunião" }
            let c = MeetingController(store: store, folder: folder, dependencies: dependencies, observeSystem: false)
            await c.start()
            guard let meeting = c.current else { return false }
            let audio = DictationMeetingAudio(active: { c.isActive }, capturing: { c.capturesMacAudio }, open: { c.dictationStarted() },
                close: { c.dictationEnded() }, mute: { mutes += 1 }, restore: {}, meetingMic: nil)
            now = now.addingTimeInterval(10)
            guard await beginDictation(audio: audio) else { return false }
            audio.begin(); audio.muteIfAllowed()
            guard try store.gaps(meeting.id).contains(where: { $0.reason == "Ditado" && $0.source == "microphone" && $0.end == nil }),
                  starts == 2, stops == 0, mutes == 0 else { return false }
            now = now.addingTimeInterval(30)
            func send(_ source: MeetingSource, _ start: Double, _ end: Double) throws -> MeetingSegment {
                let filename = MeetingAudioName.make(meetingID: meeting.id, source: source, start: start, end: end)
                try AudioUtils.wavData([Float](repeating: 0.2, count: 32_000)).write(to: folder.appendingPathComponent(filename))
                let block = MeetingAudioBlock(source: source, start: start, end: end, filename: filename)
                c.receive(block, meeting: meeting)
                return try store.segments(meeting.id).first { $0.audioFile == filename }!
            }
            c.networkChanged(false)
            let full = try send(.microphone, 12, 32)
            guard full.status == "done", full.text.isEmpty, full.failure == "ditado", calls == 0 else { return false }
            audio.end(); c.networkChanged(true)
            let partial = try send(.microphone, 5, 25), other = try send(.system, 12, 32)
            await settle { partial.status == "done" && other.status == "done" }
            guard calls == 2, partial.text.isEmpty, partial.failure == "eco das colunas", !other.text.isEmpty,
                  try store.gaps(meeting.id).last(where: { $0.reason == "Ditado" })?.end == 40 else { return false }
            await c.pause()
            guard await beginDictation(audio: audio) else { return false }
            audio.begin(); audio.muteIfAllowed(); audio.end()
            await c.resume(); await c.willSleep()
            guard c.state == .resuming, await beginDictation(audio: audio) else { return false }
            audio.begin(); audio.muteIfAllowed(); audio.end()
            await c.didWake()
            let gaps = try store.gaps(meeting.id).filter { $0.reason == "Ditado" }
            await c.prepareToQuit()
            guard mutes == 0, gaps.count == 6, gaps.allSatisfy({ $0.end != nil }) else { return false }
            let idle = DictationMeetingAudio(active: { false }, capturing: { false }, open: {}, close: {}, mute: { mutes += 1 }, restore: {}, meetingMic: nil)
            idle.begin(); idle.muteIfAllowed(); idle.end()
            return mutes == 1
        } catch { print("FALHA ditado na reunião: \(error)"); return false }
    }

    private static func settle(_ done: () -> Bool) async {
        for _ in 0..<500 {
            if done() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}
