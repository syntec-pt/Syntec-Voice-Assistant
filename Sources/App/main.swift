import AppKit

// Modo de teste sem interface: SyntecVoiceAssistant --test-file audio.aiff [opções]
if CommandLine.arguments.contains("--test-statusicon") {
    MainActor.assumeIsolated {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task { @MainActor in exit(await StatusIconTests.run() ? 0 : 1) }
    }
    NSApplication.shared.run()
} else if CommandLine.arguments.contains("--print-settings") {
    SettingsDump.run()
    exit(0)
} else if CommandLine.arguments.contains("--test-meeting") {
    let coreOK = MeetingTests.run()
    let microphoneOK = MicrophoneTests.run()
    let storeOK = MainActor.assumeIsolated { MeetingStoreTests.run() }
    MainActor.assumeIsolated {
        _ = Task { @MainActor in
            let audioOK = await MeetingAudioTests.run()
            let lifecycleOK = await MeetingLifecycleTests.run()
            let echoOK = await MeetingEchoTests.run(folder: FileManager.default.temporaryDirectory)
            let repliesOK = await MeetingReplyTests.run()
            let notesOK = await MeetingNotesTests.run()
            let phase5OK = await Phase5Tests.run()
            exit(coreOK && microphoneOK && storeOK && audioOK && lifecycleOK && repliesOK && echoOK && notesOK && phase5OK ? 0 : 1)
        }
    }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--test-learner") {
    exit(LearnerTests.run() ? 0 : 1)
} else if CommandLine.arguments.contains("--test-hotkeys") {
    let ok = MainActor.assumeIsolated { HotkeyTests.run() }
    exit(ok ? 0 : 1)
} else if let i = CommandLine.arguments.firstIndex(of: "--snapshots"), i + 1 < CommandLine.arguments.count {
    let dir = URL(fileURLWithPath: CommandLine.arguments[i + 1])
    MainActor.assumeIsolated {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task { @MainActor in await Snapshots.render(to: dir); exit(0) }
    }
    NSApplication.shared.run()
} else if CommandLine.arguments.contains("--test-file") {
    TestRunner.start()
    RunLoop.main.run()
} else {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
