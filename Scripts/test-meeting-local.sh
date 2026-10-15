#!/bin/bash
# Verifica o núcleo e a escrita de blocos com as Command Line Tools, sem Xcode nem SwiftData.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/sva-meeting.XXXXXX")
trap 'rm -rf "$work"' EXIT
# O protocolo existente depende deste tipo das definições. Não é exercitado por estes testes.
cat > "$work/Language.swift" <<'SWIFT'
enum DictationLanguage { case auto }
SWIFT
cat > "$work/main.swift" <<'SWIFT'
import Foundation
let coreOK = MeetingTests.run()
MainActor.assumeIsolated {
    _ = Task { @MainActor in
        let audioOK = await MeetingAudioTests.run()
        exit(coreOK && audioOK ? 0 : 1)
    }
}
RunLoop.main.run()
SWIFT
swiftc -module-cache-path "$work/cache" \
    Sources/Audio/AudioRecorder.swift Sources/Transcription/TranscriptionEngine.swift \
    Sources/Meetings/MeetingCore.swift Sources/Meetings/MeetingPrompts.swift \
    Sources/Meetings/MeetingAudio.swift Sources/Debug/MeetingTests.swift \
    Sources/Debug/MeetingAudioTests.swift "$work/Language.swift" "$work/main.swift" \
    -o "$work/test-meeting"
"$work/test-meeting"
