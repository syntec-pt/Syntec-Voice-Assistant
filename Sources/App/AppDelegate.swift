import AppKit
import SwiftUI
import Combine
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?
    private var cancellables = Set<AnyCancellable>()
    private let controller = DictationController.shared
    private var lastPrune = Date()

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
        setupEditMenu()
        applyStatusItemVisibility()
        DataStore.shared.pruneHistory()
        DataStore.shared.importDictionaryFile()
        DataStore.shared.importSnippetsFile()
        DataStore.shared.importStyleFile()
        AudioArchive.prune()
        _ = MeetingController.shared
        MeetingDetector.shared.start()
        refreshLoginRegistration()
        AudioArchive.prewarmEncoder()
        // Ficheiros de importação (do MCP ou à mão) entram sem reiniciar; os áudios velhos saem de hora a hora.
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                DataStore.shared.importDictionaryFile()
                DataStore.shared.importSnippetsFile()
                DataStore.shared.importStyleFile()
                guard let self, Date().timeIntervalSince(self.lastPrune) > 3600 else { return }
                self.lastPrune = Date()
                AudioArchive.prune(); DataStore.shared.pruneHistory()
            }
        }

        DiagLog.write("arranque: AX=\(Permissions.accessibility) mic=\(Permissions.microphone.rawValue)")
        let hotkeyOK = Permissions.accessibility && controller.hotkeys.install()
        // Se a autorização chegar depois do arranque, liga o atalho sozinho (sem ter de reabrir a app).
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { t.invalidate(); return }
                if !self.controller.hotkeys.isInstalled, Permissions.accessibility { _ = self.controller.hotkeys.install() }
                if self.controller.hotkeys.isInstalled { t.invalidate() }
            }
        }
        let s = Settings.shared
        if s.transcription == .local || (s.fallbackToLocal && LocalWhisper.shared.isDownloaded(s.localModel)) {
            Task { await LocalWhisper.shared.prepare(s.localModel) }
        }
        if s.cleanup == .claudeCode || s.commandProvider == .claudeCode { ClaudeCodeProcessor.shared.warmUp() }
        if s.transcription == .openrouter { Task { await OpenRouterCatalog.shared.load() } }

        if !s.onboardingDone || !hotkeyOK || Permissions.microphone != .authorized {
            SettingsNavigation.shared.section = .permissions
            openSettings()
            s.onboardingDone = true
        }
        if let button = statusItem.button, button.image != nil {
            iconAnimator.bind(to: controller.$phase, button: button)
        } else {
            controller.$phase.sink { [weak self] phase in self?.refreshStatusTitle(phase) }.store(in: &cancellables)
        }
        OverlayController.shared.applyVisibilitySetting()
    }

    /// Uma tentativa por versão/build, só quando a pessoa já tinha ativado o arranque.
    private func refreshLoginRegistration() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let stamp = version + "/" + build
        let defaults = UserDefaults.standard
        guard SMAppService.mainApp.status == .enabled,
              defaults.string(forKey: "loginRegistrationVersion") != stamp else { return }
        defaults.set(stamp, forKey: "loginRegistrationVersion")
        Task {
            do {
                try await SMAppService.mainApp.unregister()
                try SMAppService.mainApp.register()
                DiagLog.write("arranque: início de sessão registado de novo")
            } catch { DiagLog.write("arranque: falhou o novo registo de início de sessão: \(error.localizedDescription)") }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let meeting = MeetingController.shared
        guard meeting.transitioning || meeting.state == .recording || meeting.state == .paused || meeting.state == .resuming else { return .terminateNow }
        Task { await meeting.prepareToQuit(); sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        SystemAudio.restore()
        ClaudeCodeProcessor.shared.shutdown()
    }

    /// Apps só de barra de menus não têm menu Editar, e sem ele Cmd+V/C/X/A não funcionam nos campos de texto.
    private func setupEditMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); appItem.submenu = NSMenu(); main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Editar")
        edit.addItem(withTitle: "Desfazer", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Refazer", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cortar", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copiar", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Colar", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Selecionar tudo", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    // MARK: Barra de menus

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let icon = Bundle.main.image(forResource: "menubar") {
            icon.isTemplate = true   // o macOS recolore para barra clara, escura e item selecionado
            statusItem.button?.image = icon
            statusItem.button?.setAccessibilityLabel("Syntec Voice Assistant")
        } else {
            // Até chegar o ícone do Flaticon, fica só texto.
            statusItem.button?.title = "SVA"
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    private lazy var iconAnimator = StatusIconAnimator(level: { [weak self] in self?.controller.level ?? 0 })

    /// Sem ícone (fallback de texto). Recebe o estado NOVO: nunca ler controller.phase dentro do sink.
    private func refreshStatusTitle(_ phase: DictationController.Phase) {
        switch phase {
        case .recording: statusItem.button?.title = "SVA ●"
        case .processing: statusItem.button?.title = "SVA …"
        default: statusItem.button?.title = "SVA"
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let s = Settings.shared
        func item(_ title: String, _ sel: Selector?, _ key: String = "") -> NSMenuItem {
            let it = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            it.target = self
            return it
        }
        let status = NSMenuItem(title: statusText(), action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        var recording = false
        if case .recording = controller.phase { recording = true }
        menu.addItem(item(recording ? "Parar ditado" : "Iniciar ditado", #selector(toggleDictation)))
        menu.addItem(item("Mostrar notas", #selector(openNotes)))
        menu.addItem(item("Reuniões…", #selector(openMeetings)))
        let meeting = MeetingController.shared
        if meeting.state == .recording || meeting.state == .paused || meeting.state == .resuming {
            menu.addItem(item("Terminar reunião", #selector(finishMeeting)))
        } else if meeting.canStart {
            menu.addItem(item("Iniciar reunião", #selector(startMeeting)))
        }
        let copy = item("Copiar último ditado", controller.lastResult.isEmpty ? nil : #selector(copyLast))
        menu.addItem(copy) // desativado (não escondido) quando ainda não há ditado
        if controller.canRetry { menu.addItem(item("Tentar outra vez o ditado que falhou", #selector(retryLast))) }
        menu.addItem(.separator())

        let engines = NSMenuItem(title: "Motores", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for line in ["Transcrição: \(Self.shortName(transcription: s))", "Limpeza: \(Self.shortName(cleanup: s.cleanup, s))"] {
            let it = NSMenuItem(title: line, action: nil, keyEquivalent: ""); it.isEnabled = false; sub.addItem(it)
        }
        sub.addItem(.separator())
        for p in EnginePreset.allCases {
            let it = item(p.label, #selector(choosePreset(_:)))
            it.representedObject = p.rawValue
            it.state = s.preset == p ? .on : .off
            sub.addItem(it)
        }
        engines.submenu = sub
        menu.addItem(engines)
        let pos = NSMenuItem(title: "Posição da barra", action: nil, keyEquivalent: "")
        let posMenu = NSMenu()
        for p in BarPosition.allCases {
            let it = item(p.label, #selector(chooseBarPosition(_:)))
            it.representedObject = p.rawValue
            it.state = s.barPosition == p ? .on : .off
            posMenu.addItem(it)
        }
        pos.submenu = posMenu
        menu.addItem(pos)
        menu.addItem(item(controller.hotkeys.paused ? "Retomar atalhos" : "Pausar atalhos", #selector(togglePause)))
        menu.addItem(.separator())

        menu.addItem(item("Definições…", #selector(openSettingsAction), ","))
        menu.addItem(item("Histórico…", #selector(openHistory)))
        menu.addItem(item("Áudios…", #selector(openAudios)))
        menu.addItem(item("Sobre o Syntec Voice Assistant", #selector(showAbout)))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Sair do Syntec Voice Assistant", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc private func toggleDictation() {
        if case .recording = controller.phase { controller.finish() } else { controller.begin(mode: .handsFree) }
    }

    @objc private func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [.applicationName: "Syntec Voice Assistant"])
    }

    /// Reabrir a app (Finder, Spotlight) abre as definições: o ícone da barra pode estar escondido.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return false
    }

    func applyStatusItemVisibility() { statusItem?.isVisible = Settings.shared.showMenuBarIcon }

    /// Nome curto do modelo (sem o prefixo do fornecedor), para o menu não ficar largo.
    static func shortName(transcription s: Settings) -> String {
        switch s.transcription {
        case .local: return s.localModel == .turbo ? "Whisper turbo (local)" : "Whisper small (local)"
        case .openrouter: return String(s.openRouterTranscribeModel.split(separator: "/").last ?? "")
        case .openai: return s.openAITranscribeModel
        case .groq: return s.groqTranscribeModel
        }
    }

    static func shortName(cleanup p: CleanupProvider, _ s: Settings) -> String {
        switch p {
        case .off: return "desligada"
        case .appleLocal: return "Apple Intelligence"
        case .openrouter: return String(s.openRouterModel.split(separator: "/").last ?? "")
        case .claudeAPI: return s.claudeModel
        case .claudeCode: return "Claude Code"
        case .openai: return s.openAIChatModel
        }
    }

    private func statusText() -> String {
        if !Permissions.accessibility { return "Falta autorizar a acessibilidade" }
        if Permissions.microphone != .authorized { return "Falta autorizar o microfone" }
        if controller.hotkeys.paused { return "Atalho em pausa" }
        let b = Settings.shared.binding(.dictation)
        guard b.enabled else { return "Atalho de ditar desligado" }
        return "\(b.activation == .hold ? "Mantém" : "Carrega em") \(b.shortcut.displayName) para ditar"
    }

    @objc private func choosePreset(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let p = EnginePreset(rawValue: raw) else { return }
        Settings.shared.apply(preset: p)
        if Settings.shared.cleanup == .claudeCode { ClaudeCodeProcessor.shared.warmUp() }
    }
    @objc private func chooseBarPosition(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let p = BarPosition(rawValue: raw) else { return }
        Settings.shared.barPosition = p
        OverlayController.shared.position()
        OverlayController.shared.applyVisibilitySetting()
    }
    @objc private func retryLast() { controller.retryLast() }

    @objc private func copyLast() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(controller.lastResult, forType: .string)
    }
    @objc private func togglePause() { controller.hotkeys.paused.toggle() }
    @objc private func openSettingsAction() { openSettings() }
    @objc private func openMeetings() { SettingsNavigation.shared.section = .meetings; openSettings() }
    @objc private func startMeeting() { openMeetings(); Task { await MeetingController.shared.start() } }
    @objc private func finishMeeting() { openMeetings(); Task { await MeetingController.shared.finish() } }
    @objc private func openNotes() { NotesWindow.shared.show() }
    @objc private func openHistory() { SettingsNavigation.shared.section = .history; openSettings() }
    @objc private func openAudios() { SettingsNavigation.shared.section = .audios; openSettings() }

    func openSettings() {
        if settingsWindow == nil {
            let host = NSHostingController(rootView: SettingsView().modelContainer(DataStore.shared.container))
            let w = NSWindow(contentViewController: host)
            w.title = "Definições"
            w.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.backgroundColor = NSColor(Sy.n0)
            w.standardWindowButton(.zoomButton)?.isEnabled = false
            w.setFrameAutosaveName("SettingsWindow")
            w.setContentSize(NSSize(width: 900, height: 620))
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}
