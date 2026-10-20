#!/bin/bash
# Executa código real com substitutos explícitos das dependências indisponíveis nas Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/sva-phase5.XXXXXX")
trap 'rm -rf "$work"' EXIT
python3 - "$work" <<'PY'
from pathlib import Path
import sys
work = Path(sys.argv[1])
work.joinpath('Models.swift').write_text(Path('Sources/Meetings/MeetingModels.swift').read_text().replace('import SwiftData', '').replace('@Model ', ''))
models = Path('Sources/Data/Models.swift').read_text().split('@MainActor')[0]
work.joinpath('DictationModels.swift').write_text(models.replace('import SwiftData', '').replace('@Model ', ''))
settings = Path('Sources/Core/Settings.swift').read_text().split('final class Settings:')[0]
work.joinpath('Enums.swift').write_text(settings)
capture = Path('Sources/Debug/MeetingLifecycleTests.swift').read_text().split('@MainActor')[0]
work.joinpath('Capture.swift').write_text(capture.replace('import SwiftData', ''))
silence = Path('Sources/Debug/MeetingLifecycleTests.swift').read_text().split('    static func silence(')[1].split('    private static func meetingCopy')[0]
work.joinpath('Silence.swift').write_text('import AVFoundation\nimport Foundation\n@MainActor enum MeetingLifecycleTests { static func silence(' + silence + '}')
live = Path('Sources/Meetings/MeetingLiveTranscriber.swift').read_text().split('enum MeetingLiveStats')[1]
work.joinpath('Stats.swift').write_text('import Foundation\nenum MeetingLiveStats' + live)
transcription = Path('Sources/Transcription/TranscriptionEngine.swift').read_text()
a = transcription.index('struct EngineError:')
b = transcription.index('enum TranscriptCleaner')
work.joinpath('Transcription.swift').write_text(transcription[:a] + transcription[b:])
PY
cat > "$work/main.swift" <<'SWIFT'
import Foundation
Task { @MainActor in
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let core = MeetingTests.run()
    let audio = await MeetingAudioTests.run()
    let dictation = await MeetingDictationTests.run(folder: folder)
    print(dictation ? "OK ciclo real do ditado com gravador falso" : "FALHA ciclo real do ditado")
    let microphone = MicrophoneTests.run()
    let silence = await MeetingLifecycleTests.silence(folder: folder)
    let echo = await MeetingEchoTests.run(folder: folder)
    let replies = await MeetingReplyTests.run()
    let notes = await MeetingNotesTests.run()
    let phase5 = await Phase5Tests.run()
    let ok = core && audio && dictation && microphone && replies && silence && echo && notes && phase5
    print(ok ? "FASE 5: TODOS OS ENSAIOS LOCAIS PASSARAM" : "FASE 5: ENSAIOS A FALHAR")
    exit(ok ? 0 : 1)
}
RunLoop.main.run()
SWIFT
sources=( \
    Sources/Audio/AudioOperationQueue.swift Sources/Core/MeetingMicrophoneMute.swift Sources/Audio/AudioRecorder.swift Sources/Audio/MicrophoneDevices.swift Sources/Audio/SystemAudio.swift \
    Sources/Meetings/MeetingCore.swift Sources/Meetings/MeetingPrompts.swift Sources/Meetings/MeetingDetection.swift \
    Sources/Meetings/MeetingAudio.swift Sources/Meetings/MeetingController.swift Sources/Meetings/MeetingEnvironment.swift Sources/Meetings/MeetingLiveReplies.swift \
    Sources/Core/DictationController.swift Sources/Core/DictationMeetingAudio.swift \
    Sources/Processing/LocalRules.swift Sources/Processing/TextProcessor.swift \
    Sources/Debug/MeetingTests.swift Sources/Debug/MeetingAudioTests.swift Sources/Debug/MeetingDictationTests.swift \
    Sources/Debug/Phase5Tests.swift Sources/Debug/MeetingNotesTests.swift Sources/Debug/MicrophoneTests.swift Sources/Debug/MeetingReplyTests.swift Sources/Debug/MeetingEchoTests.swift \
    Scripts/Support/Phase3Stubs.swift "$work/Models.swift" "$work/DictationModels.swift" "$work/Enums.swift" \
    "$work/Capture.swift" "$work/Stats.swift" "$work/Silence.swift" "$work/Transcription.swift" "$work/main.swift" )
compiler_flags=(-swift-version 5 -module-cache-path "${TMPDIR:-/tmp}/sva-phase5/cache")
if [ "${SVA_CACHED_SDK_ONLY:-0}" = 1 ]; then
    compiler_flags+=(-Xfrontend -disable-building-interface)
fi
echo "TYPECHECK Swift 5"
swiftc -typecheck "${compiler_flags[@]}" "${sources[@]}"
echo "COMPILAÇÃO dos ensaios com stubs"
swiftc "${compiler_flags[@]}" "${sources[@]}" -o "$work/test"
"$work/test"
