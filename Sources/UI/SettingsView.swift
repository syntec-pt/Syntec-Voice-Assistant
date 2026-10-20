import SwiftUI
import AppKit
import Combine
import SwiftData
import ServiceManagement

enum SettingsSection: String, CaseIterable, Identifiable {
    case general = "Geral", engines = "Motores", keys = "Chaves de API", context = "Contexto e estilo",
         dictionary = "Dicionário", snippets = "Snippets", history = "Histórico", audios = "Áudios", permissions = "Permissões",
         meetings = "Reuniões"
    var id: String { rawValue }
}

final class SettingsNavigation: ObservableObject {
    static let shared = SettingsNavigation()
    @Published var section: SettingsSection = SettingsSection(rawValue: UserDefaults.standard.string(forKey: "lastSettingsSection") ?? "") ?? .general {
        didSet { UserDefaults.standard.set(section.rawValue, forKey: "lastSettingsSection") }
    }
}

struct SettingsView: View {
    @ObservedObject var nav = SettingsNavigation.shared

    var body: some View {
        HStack(spacing: 0) {
            SySidebar(nav: nav)
            if nav.section == .meetings {
                MeetingsView().modelContainer(MeetingStore.shared.container)
            } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch nav.section {
                    case .general: GeneralPane()
                    case .engines: EnginesPane()
                    case .keys: KeysPane()
                    case .context: ContextPane()
                    case .dictionary: DictionaryPane()
                    case .snippets: SnippetsPane()
                    case .history: HistoryPane()
                    case .audios: AudiosPane()
                    case .permissions: PermissionsPane()
                    case .meetings: EmptyView()
                    }
                }
                .padding(.horizontal, 28).padding(.top, 38).padding(.bottom, 28)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollContentBackground(.hidden)
            }
        }
        .background(Sy.n0)
        .font(.sy(13))
        .foregroundStyle(Sy.t1)
        .tint(Sy.teal)
        .toggleStyle(SyToggleStyle())
        .labeledContentStyle(SyLabeledStyle())
        .buttonStyle(SyCapStyle())
        .frame(minWidth: 860, minHeight: 600)
    }
}

/// Barra lateral ao estilo do Syntec HQ: logótipo, grupos em maiúsculas com contagem, item ativo realçado.
struct SySidebar: View {
    @ObservedObject var nav: SettingsNavigation
    @Query private var dict: [DictionaryEntry]
    @Query private var snippets: [Snippet]
    @Query private var history: [HistoryEntry]

    private let groups: [(String, [SettingsSection])] = [
        ("Ditado", [.general, .engines, .context]),
        ("Reuniões", [.meetings]),
        ("Conteúdo", [.dictionary, .snippets, .history, .audios]),
        ("Sistema", [.keys, .permissions]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Syntec Voice").font(.sy(13, .semibold)).foregroundStyle(Sy.t1)
                    Text("ditado por voz").font(.sy(11)).foregroundStyle(Sy.t3)
                }
            }
            .padding(.horizontal, 14).padding(.top, 40).padding(.bottom, 18)

            ForEach(groups, id: \.0) { group in
                Text(group.0.uppercased()).font(.sy(10.5, .medium)).tracking(1.2).foregroundStyle(Sy.t3)
                    .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 6)
                ForEach(group.1) { section in
                    SidebarItem(title: section.rawValue, count: count(section), selected: nav.section == section) {
                        nav.section = section
                    }
                }
            }
            Spacer()
        }
        .padding(.horizontal, 8)
        .frame(width: 220)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Sy.n1)
        .overlay(alignment: .trailing) { Rectangle().fill(Sy.l1).frame(width: 1) }
    }

    private func count(_ s: SettingsSection) -> Int? {
        switch s {
        case .dictionary: return dict.count
        case .snippets: return snippets.count
        case .history: return history.filter { Calendar.current.isDateInToday($0.date) }.count
        default: return nil
        }
    }
}

private struct SidebarItem: View {
    let title: String
    let count: Int?
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title).font(.sy(13, selected ? .medium : .regular)).foregroundStyle(selected || hover ? Sy.t1 : Sy.t2)
                Spacer()
                if let count, count > 0 { Text("\(count)").font(.sy(11, .medium)).monospacedDigit().foregroundStyle(Sy.t3) }
            }
            .padding(.horizontal, 10).frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: Sy.rLinha, style: .continuous)
                    .fill(selected ? Sy.a3 : (hover ? Sy.a2 : .clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: Sy.rLinha, style: .continuous)
                    .strokeBorder(selected ? Sy.l2 : .clear, lineWidth: 1)
            )
            .shadow(color: selected ? Sy.teal.opacity(0.18) : .clear, radius: 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(Sy.medio, value: hover)
    }
}

// MARK: Componentes

/// Cabeçalho da secção, com o único brilho do ecrã.
struct PaneHeader: View {
    let title: String; let subtitle: String
    var body: some View { SyPageShell(eyebrow: "Syntec Voice · Definições", title: title, subtitle: subtitle) }
}

/// Cartão do sistema visual do Syntec HQ.
struct Card<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View { SyCard(title: title) { content } }
}

struct StatusLine: View {
    let ok: Bool; let text: String
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(ok ? Sy.bom : Sy.cobre).frame(width: 7, height: 7)
            Text(text).font(.sy(12.5)).foregroundStyle(Sy.t3)
        }
    }
}

// MARK: Geral

struct GeneralPane: View {
    @ObservedObject private var microphones = MicrophoneDevices.shared
    @ObservedObject var s = Settings.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        PaneHeader(title: "Geral", subtitle: "Atalho, idioma e comportamento da app.")
        ForEach(ShortcutAction.allCases) { action in
            ShortcutRow(action: action, binding: Binding(
                get: { s.binding(action) },
                set: { s.bindings[action] = $0 }))
        }
        Card(title: "Como funciona") {
            Text("Pode ser uma só tecla (fn, Option direita, F5) ou uma combinação (fn + Control, Control + Option + Espaço). Em \"Manter premido\" com um atalho só de modificadoras, Espaço a meio passa a mãos livres. Esc cancela sempre.")
                .font(.sy(12.5)).foregroundStyle(Sy.t3).fixedSize(horizontal: false, vertical: true)
            if s.bindings.values.contains(where: { $0.enabled && $0.shortcut.modifiers.contains(.fn) }) {
                Text("Com a tecla fn, em Definições do Sistema > Teclado escolhe \"Premir a tecla fn: Não fazer nada\" para não abrir os emojis.")
                    .font(.sy(12.5)).foregroundStyle(Sy.t3).fixedSize(horizontal: false, vertical: true)
                Button("Abrir definições do teclado") { Permissions.openKeyboardSettings() }
            }
        }
        Card(title: "IDIOMA") {
            SyPicker("Idioma do ditado", selection: $s.language) { ForEach(DictationLanguage.allCases) { Text($0.label).tag($0) } }
        }
        Card(title: "ÁUDIO") {
            SyPicker("Microfone", selection: $s.microphoneUID) {
                Text("Predefinido do sistema").tag("")
                ForEach(microphones.devices) { Text($0.name).tag($0.uid) }
                if !s.microphoneUID.isEmpty && !microphones.devices.contains(where: { $0.uid == s.microphoneUID }) {
                    Text("Indisponível (a usar o predefinido)").tag(s.microphoneUID)
                }
            }
            Text("Com os AirPods como microfone, o som deles passa a qualidade de chamada. O microfone do Mac evita isso.")
                .font(.sy(12.5)).foregroundStyle(Sy.t3).fixedSize(horizontal: false, vertical: true)
        }
        Card(title: "COMPORTAMENTO") {
            Toggle("Mostrar sempre a barra de ditado", isOn: $s.alwaysShowBar)
                .onChange(of: s.alwaysShowBar) { _, _ in OverlayController.shared.applyVisibilitySetting() }
            SyPicker("Posição da barra", selection: $s.barPosition) { ForEach(BarPosition.allCases) { Text($0.label).tag($0) } }
                .pickerStyle(.menu)
                .onChange(of: s.barPosition) { _, _ in OverlayController.shared.position(); OverlayController.shared.applyVisibilitySetting() }
            Toggle("Mostrar o ícone na barra de menus", isOn: $s.showMenuBarIcon)
                .onChange(of: s.showMenuBarIcon) { _, _ in (NSApp.delegate as? AppDelegate)?.applyStatusItemVisibility() }
            if !s.showMenuBarIcon {
                Text("Para voltar aqui, abre o Syntec Voice Assistant outra vez no Finder ou no Spotlight.")
                    .font(.sy(12.5)).foregroundStyle(Sy.t3)
            }
            Toggle("Silenciar o som do Mac enquanto ditas", isOn: $s.muteWhileDictating)
            Toggle("Desligar o microfone da reunião (Zoom e Meet) enquanto ditas", isOn: $s.muteMeetingMicWhileDictating)
            Toggle("Sons ao começar e acabar", isOn: $s.playSounds)
            Toggle("Repor o clipboard depois de colar", isOn: $s.restoreClipboard)
            Toggle("Abrir ao iniciar sessão", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { _, on in
                    do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                    catch { launchAtLogin = SMAppService.mainApp.status == .enabled }
                }
        }
    }
}

/// Um atalho em secção própria: interruptor, teclas (com Gravar) e modo de ativação.
struct ShortcutRow: View {
    let action: ShortcutAction
    @Binding var binding: ShortcutBinding
    @State private var recording = false
    @State private var warning: String?

    var body: some View {
        Card(title: action.title) {
            Toggle("Ativo", isOn: $binding.enabled)
            if binding.enabled {
                LabeledContent("Teclas") {
                    HStack(spacing: 8) {
                        Text(recording ? "Prime o atalho…" : binding.shortcut.displayName)
                            .font(.sy(12.5, .medium))
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(Capsule().fill(recording ? Sy.teal.opacity(0.18) : Sy.a3)).overlay(Capsule().strokeBorder(recording ? Sy.teal.opacity(0.6) : Sy.l2))
                        Button(recording ? "Cancelar" : "Gravar…") { toggleRecording() }
                    }
                }
                SyPicker("Ativação", selection: $binding.activation) {
                    ForEach(ShortcutActivation.allCases) { Text($0.label).tag($0) }
                }
                if let warning { Text(warning).font(.sy(12)).foregroundStyle(Sy.cobre) }
            }
        }
    }

    private func toggleRecording() {
        let hk = DictationController.shared.hotkeys
        if recording { hk.cancelRecording(); recording = false; return }
        guard hk.isInstalled else { warning = "Autoriza primeiro a Acessibilidade (secção Permissões)."; return }
        warning = nil
        recording = true
        hk.recordShortcut { new in
            recording = false
            guard let new, !new.isEmpty else { return }
            if new.isModifierOnly && [ModifierKeys.leftShift, .leftCommand, .leftControl, .leftOption].contains(new.modifiers) {
                warning = "\(new.displayName) sozinha é usada a toda a hora; prefere fn ou uma tecla do lado direito."
            }
            for other in ShortcutAction.allCases where other != action {
                let o = Settings.shared.binding(other)
                if o.enabled && o.shortcut == new { warning = "Este atalho já está em \(other.title)." }
            }
            binding.shortcut = new
        }
    }
}

// MARK: Motores

struct EnginesPane: View {
    @ObservedObject var s = Settings.shared
    @ObservedObject var whisper = LocalWhisper.shared

    var body: some View {
        PaneHeader(title: "Motores", subtitle: "Escolhe onde corre cada fase. Podes misturar: por exemplo, transcrever no Mac e limpar na nuvem.")
        Card(title: "PREDEFINIÇÃO") {
            Picker("", selection: Binding(get: { s.preset }, set: { s.apply(preset: $0); warm() })) {
                ForEach(EnginePreset.allCases) { Text($0.label).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            Text(presetHint).font(.sy(12.5)).foregroundStyle(Sy.t3).fixedSize(horizontal: false, vertical: true)
        }
        Card(title: "1. TRANSCRIÇÃO (VOZ PARA TEXTO)") {
            SyPicker("Motor", selection: $s.transcription) { ForEach(TranscriptionProvider.allCases) { Text($0.label).tag($0) } }
            if s.transcription == .local {
                localModelControls
            }
            if s.transcription == .openrouter {
                OpenRouterModelPicker(title: "Modelo de transcrição", selection: $s.openRouterTranscribeModel, audioOnly: true)
                OpenRouterProviderPicker(model: s.openRouterTranscribeModel, provider: $s.openRouterTranscribeProvider)
                Text("Com um fornecedor escolhido, o pedido vai só para ele; se ele falhar, a transcrição falha em vez de passar para outro.")
                    .font(.sy(12)).foregroundStyle(Sy.t3)
            }
            if s.transcription == .openai { SyField("Modelo OpenAI", text: $s.openAITranscribeModel) }
            if s.transcription == .groq { SyField("Modelo Groq", text: $s.groqTranscribeModel) }
        }
        Card(title: "2. LIMPEZA DO TEXTO") {
            SyPicker("Motor", selection: $s.cleanup) { ForEach(CleanupProvider.allCases) { Text($0.label).tag($0) } }
                .onChange(of: s.cleanup) { _, _ in warm() }
            providerDetails(s.cleanup)
        }
        Card(title: "3. MODO COMANDO") {
            SyPicker("Motor", selection: $s.commandProvider) { ForEach(CleanupProvider.allCases.filter { $0 != .off }) { Text($0.label).tag($0) } }
                .onChange(of: s.commandProvider) { _, _ in warm() }
            if s.commandProvider == .openrouter {
                OpenRouterModelPicker(title: "Modelo do modo comando", selection: $s.openRouterCommandModel, audioOnly: false)
            }
        }
        Card(title: "RESERVA") {
            Toggle("Se a nuvem falhar, usar o motor local", isOn: $s.fallbackToLocal)
            if s.fallbackToLocal && s.transcription.isCloud {
                Text(whisper.isDownloaded(s.localModel)
                     ? "A transcrição de reserva usa o Whisper local que já está no Mac."
                     : "Sem modelo local no Mac, a transcrição não tem reserva (a limpeza recorre à Apple Intelligence). Só descarregas se quiseres.")
                    .font(.sy(12.5)).foregroundStyle(Sy.t3).fixedSize(horizontal: false, vertical: true)
                localModelControls
            }
            Text("Se tudo falhar, o ditado é colado na mesma, só com a limpeza mínima. Nunca se perde o que disseste.")
                .font(.sy(12.5)).foregroundStyle(Sy.t3)
        }
    }

    @ViewBuilder private var localModelControls: some View {
            SyPicker("Modelo local", selection: $s.localModel) { ForEach(LocalWhisperModel.allCases) { Text($0.label).tag($0) } }
            HStack {
                StatusLine(ok: whisper.state == .ready, text: whisperStatus)
                Spacer()
                if whisper.isDownloaded(s.localModel) && !isBusyLoading {
                    Button("Apagar modelo") { LocalWhisper.shared.remove(s.localModel) }
                }
                if whisper.state != .ready {
                    Button(whisper.isDownloaded(s.localModel) ? "Carregar modelo" : "Descarregar modelo") {
                        Task { await LocalWhisper.shared.prepare(s.localModel) }
                    }.disabled(isBusyLoading)
                }
            }
    }

    @ViewBuilder private func providerDetails(_ p: CleanupProvider) -> some View {
        switch p {
        case .appleLocal:
            StatusLine(ok: AppleLocalProcessor.isAvailable, text: "Apple Intelligence: \(AppleLocalProcessor.availabilityDescription)")
        case .claudeAPI:
            SyField("Modelo Claude", text: $s.claudeModel)
            StatusLine(ok: Keychain.has(.anthropic), text: Keychain.has(.anthropic) ? "Chave da Anthropic guardada" : "Falta a chave da Anthropic (secção Chaves de API)")
        case .claudeCode:
            SyField("Modelo (haiku, sonnet, opus)", text: $s.claudeCodeModel)
            SyField("Caminho do claude (vazio = automático)", text: $s.claudeCodePath)
            let path = ClaudeCodeProcessor.findClaude()
            StatusLine(ok: path != nil, text: path.map { "Claude Code encontrado em \($0)" } ?? "Claude Code não encontrado neste Mac")
            Text("Usa a tua subscrição do Claude Code, sem custos de API. É mais lento do que a chave de API (cerca de 3 a 6 s por limpeza), porque passa pelo Claude Code.")
                .font(.sy(12.5)).foregroundStyle(Sy.t3).fixedSize(horizontal: false, vertical: true)
        case .openrouter:
            OpenRouterModelPicker(title: "Modelo de limpeza", selection: $s.openRouterModel, audioOnly: false)
            OpenRouterProviderPicker(model: s.openRouterModel, provider: $s.openRouterCleanupProvider)
            Text("Medido: anthropic/claude-haiku-5.5 cerca de 1,2 s (melhor qualidade); openai/gpt-oss-120b com o fornecedor Cerebras cerca de 0,4 s (o mais rápido).")
                .font(.sy(12)).foregroundStyle(Sy.t3).fixedSize(horizontal: false, vertical: true)
            StatusLine(ok: Keychain.has(.openrouter), text: Keychain.has(.openrouter) ? "Chave do OpenRouter guardada" : "Falta a chave do OpenRouter (secção Chaves de API)")
        case .openai:
            SyField("Modelo OpenAI", text: $s.openAIChatModel)
            StatusLine(ok: Keychain.has(.openai), text: Keychain.has(.openai) ? "Chave da OpenAI guardada" : "Falta a chave da OpenAI")
        case .off:
            Text("Só regras simples: tira hesitações, aplica o dicionário e os comandos \"nova linha\" e \"novo parágrafo\".")
                .font(.sy(12.5)).foregroundStyle(Sy.t3)
        }
    }

    private func warm() {
        if s.cleanup == .claudeCode || s.commandProvider == .claudeCode { ClaudeCodeProcessor.shared.warmUp() }
        if s.transcription == .local || (s.fallbackToLocal && LocalWhisper.shared.isDownloaded(s.localModel)) { Task { await LocalWhisper.shared.prepare(s.localModel) } }
    }

    private var presetHint: String {
        switch s.preset {
        case .allLocal: return "Nada sai do Mac. Grátis e funciona sem internet."
        case .allCloud: return "Transcrição e limpeza pelo OpenRouter: só precisas dessa chave."
        case .mixed: return "Combinação à tua medida, fase a fase."
        }
    }

    private var isBusyLoading: Bool {
        switch whisper.state { case .downloading, .loading: return true; default: return false }
    }

    private var whisperStatus: String {
        switch whisper.state {
        case .notLoaded: return whisper.isDownloaded(s.localModel) ? "Modelo descarregado, por carregar" : "Modelo por descarregar"
        case .downloading(let p): return String(format: "A descarregar… %.0f%%", p * 100)
        case .loading: return "A carregar o modelo (a primeira vez demora mais)…"
        case .ready: return "Modelo local pronto"
        case .failed(let m): return "Erro: \(m)"
        }
    }
}

// MARK: Chaves

struct KeysPane: View {
    @State private var values: [APIKey: String] = [:]
    @State private var saved: APIKey?

    var body: some View {
        PaneHeader(title: "Chaves de API", subtitle: "Guardadas no Keychain do macOS, nunca em ficheiros. Só precisas das chaves dos motores na nuvem que usares.")
        ForEach(APIKey.allCases, id: \.self) { key in
            Card(title: key.label) {
                HStack {
                    SecureField("Chave", text: Binding(get: { values[key] ?? "" }, set: { values[key] = $0 }),
                                prompt: Text(Keychain.has(key) ? "Guardada (cola outra para substituir)" : "Cola aqui a chave"))
                        .labelsHidden()
                        .textFieldStyle(.plain).font(.sy(12.5))
                        .padding(.horizontal, 10).frame(height: 28)
                        .background(RoundedRectangle(cornerRadius: Sy.rLinha).fill(Sy.a1))
                        .overlay(RoundedRectangle(cornerRadius: Sy.rLinha).strokeBorder(Sy.l1))
                    Button("Guardar") { Keychain.set(key, values[key] ?? ""); values[key] = ""; saved = key }.buttonStyle(SyFilledStyle())
                    if Keychain.has(key) { Button("Apagar") { Keychain.set(key, ""); saved = nil } }
                }
                StatusLine(ok: Keychain.has(key), text: Keychain.has(key) ? (saved == key ? "Guardada agora" : "Guardada") : "Sem chave")
            }
        }
        Text("Não precisas de chave para o Claude Code: usa o login da tua subscrição.")
            .font(.sy(12.5)).foregroundStyle(Sy.t3)
    }
}

// MARK: Contexto

struct ContextPane: View {
    @ObservedObject var s = Settings.shared
    var body: some View {
        PaneHeader(title: "Contexto e estilo", subtitle: "Como a app usa o que está no ecrã para acertar nomes e o tom.")
        Card(title: "CONTEXTO DO ECRÃ") {
            Toggle("Ler o texto à volta do cursor e o nome da app", isOn: $s.useScreenContext)
            Toggle("Ativar a leitura em apps Electron e Chrome (Slack, Notion, Discord…)", isOn: $s.enhanceElectronAX)
            Text("Campos de password nunca são lidos. O texto vai só para o motor de limpeza que escolheste; se for local, não sai do Mac.")
                .font(.sy(12.5)).foregroundStyle(Sy.t3).fixedSize(horizontal: false, vertical: true)
        }
        Card(title: "INSTRUÇÕES DE LIMPEZA") {
            Toggle("Usar as minhas instruções", isOn: $s.useCustomCleanupPrompt)
            if s.useCustomCleanupPrompt {
                TextEditor(text: $s.customCleanupPrompt)
                    .font(.system(.callout, design: .monospaced))
                    .frame(minHeight: 220)
                    .scrollContentBackground(.hidden)
                HStack {
                    Text("Aplica-se quando a limpeza está ligada (secção Motores). \"${output}\" marca onde entra o ditado.")
                        .font(.sy(12)).foregroundStyle(Sy.t3)
                    Spacer()
                    Button("Repor o prompt do Handy") { s.customCleanupPrompt = Settings.defaultCustomPrompt }
                }
            } else {
                Text("A usar as instruções da app, com o tom adaptado a cada app.").font(.sy(12.5)).foregroundStyle(Sy.t3)
            }
        }
        Card(title: "TOM") {
            Toggle("Adaptar o tom à app (email, mensagens, código, documentos)", isOn: $s.adaptToneToApp)
            Text("Preferências pessoais de estilo (opcional)").font(.sy(12.5)).foregroundStyle(Sy.t3)
            TextEditor(text: $s.personalStyle)
                .font(.sy(13)).frame(height: 80)
                .padding(6).background(RoundedRectangle(cornerRadius: Sy.rLinha).fill(Sy.a1)).overlay(RoundedRectangle(cornerRadius: Sy.rLinha).strokeBorder(Sy.l1))
            Text("Exemplo: \"Trato os clientes por você. Prefiro frases curtas. Nunca uses travessões.\"")
                .font(.sy(12.5)).foregroundStyle(Sy.t3)
        }
    }
}

// MARK: Dicionário

struct DictionaryPane: View {
    @Environment(\.modelContext) private var ctx
    @Query(sort: \DictionaryEntry.term) private var entries: [DictionaryEntry]
    @ObservedObject private var s = Settings.shared
    @State private var term = ""
    @State private var spoken = ""

    var body: some View {
        PaneHeader(title: "Dicionário", subtitle: "Nomes, marcas e termos com a grafia certa. Ajudam a transcrição e a limpeza.")
        Card(title: "APRENDER") {
            Toggle("Aprender quando corrijo uma palavra depois de ditar", isOn: $s.learnFromCorrections)
            Text("Se trocares uma palavra ditada por outra parecida (ex.: prescrição por Prescription), fica aqui e passa a sair certa.")
                .font(.sy(12)).foregroundStyle(Sy.t3)
        }
        Card(title: "ADICIONAR") {
            SyField("Termo", text: $term, prompt: "ex.: Syntec")
            SyField("Também sai como", text: $spoken, prompt: "opcional, separado por vírgulas: sintec, sin tec")
            Button("Adicionar termo") {
                let t = term.trimmingCharacters(in: .whitespaces)
                guard !t.isEmpty else { return }
                ctx.insert(DictionaryEntry(term: t, spokenAs: spoken)); try? ctx.save()
                term = ""; spoken = ""
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(SyFilledStyle())
            .disabled(term.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        Card(title: "\(entries.count) TERMOS") {
            if entries.isEmpty { Text("Ainda sem termos.").foregroundStyle(Sy.t3).font(.sy(12.5)) }
            ForEach(entries) { e in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.term).font(.sy(13, .medium))
                        if !e.spokenAs.isEmpty { Text(e.spokenAs).font(.sy(12)).foregroundStyle(Sy.t3) }
                    }
                    Spacer()
                    Button("Remover") { ctx.delete(e); try? ctx.save() }.buttonStyle(.borderless)
                }
            }
        }
    }
}

// MARK: Snippets

struct SnippetsPane: View {
    @Environment(\.modelContext) private var ctx
    @Query(sort: \Snippet.trigger) private var snippets: [Snippet]
    @State private var trigger = ""
    @State private var expansion = ""

    var body: some View {
        PaneHeader(title: "Snippets", subtitle: "Dizes o gatilho a meio do ditado e entra o texto guardado no lugar dele.")
        Card(title: "ADICIONAR") {
            SyField("Gatilho falado", text: $trigger, prompt: "ex.: a minha morada")
            LabeledContent("Texto a colar") {
                TextEditor(text: $expansion).font(.sy(13)).frame(height: 70)
                    .scrollContentBackground(.hidden)
                    .padding(6).background(RoundedRectangle(cornerRadius: Sy.rLinha).fill(Sy.a1)).overlay(RoundedRectangle(cornerRadius: Sy.rLinha).strokeBorder(Sy.l1))
            }
            Button("Adicionar snippet") {
                let t = trigger.trimmingCharacters(in: .whitespaces)
                guard !t.isEmpty, !expansion.isEmpty else { return }
                ctx.insert(Snippet(trigger: t, expansion: expansion)); try? ctx.save()
                trigger = ""; expansion = ""
            }
            .buttonStyle(SyFilledStyle())
            .disabled(trigger.trimmingCharacters(in: .whitespaces).isEmpty || expansion.isEmpty)
        }
        Card(title: "\(snippets.count) SNIPPETS") {
            if snippets.isEmpty { Text("Ainda sem snippets.").foregroundStyle(Sy.t3).font(.sy(12.5)) }
            ForEach(snippets) { sn in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sn.trigger).font(.sy(13, .medium))
                        Text(sn.expansion).font(.sy(12)).foregroundStyle(Sy.t3).lineLimit(2)
                    }
                    Spacer()
                    Button("Remover") { ctx.delete(sn); try? ctx.save() }.buttonStyle(.borderless)
                }
            }
        }
    }
}

// MARK: Histórico

struct HistoryPane: View {
    @Environment(\.modelContext) private var ctx
    @ObservedObject var s = Settings.shared
    @Query(sort: \HistoryEntry.date, order: .reverse) private var items: [HistoryEntry]
    @State private var page = 0
    @State private var playing = ""
    private let pageSize = 5

    /// Só os ditados de hoje (a contar da meia-noite), do mais recente para o mais antigo.
    private var today: [HistoryEntry] { items.filter { Calendar.current.isDateInToday($0.date) } }

    var body: some View {
        let all = today
        let pages = max(1, Int(ceil(Double(all.count) / Double(pageSize))))
        let current = min(page, pages - 1)
        let slice = all.dropFirst(current * pageSize).prefix(pageSize)

        PaneHeader(title: "Histórico", subtitle: "Os ditados de hoje. Fica só neste Mac; o áudio é apagado ao fim de \(s.audioRetentionHours) h.")
        Card(title: "GASTO E TEMPOS") {
            let month = items.filter { Calendar.current.isDate($0.date, equalTo: .now, toGranularity: .month) }
            let withTimes = all.filter { $0.transcribeSeconds > 0 }
            HStack(spacing: 24) {
                Stat(label: "Gasto hoje", value: Self.usd(all.reduce(0) { $0 + $1.costUSD }))
                Stat(label: "Gasto este mês", value: Self.usd(month.reduce(0) { $0 + $1.costUSD }))
                Stat(label: "Mediana total", value: Self.secs(Self.median(all.map(\.processingSeconds))))
                Stat(label: "Mediana transcrição", value: Self.secs(Self.median(withTimes.map(\.transcribeSeconds))))
            }
            Text("Custo devolvido pelo OpenRouter em cada pedido. Os ditados antigos, de antes desta versão, contam 0.")
                .font(.sy(11)).foregroundStyle(Sy.t4)
        }
        Card(title: "HOJE") {
            if all.isEmpty { Text("Ainda não ditaste nada hoje.").foregroundStyle(Sy.t3).font(.sy(12.5)) }
            ForEach(Array(slice)) { it in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(it.date.formatted(date: .omitted, time: .shortened)).font(.sy(12)).foregroundStyle(Sy.t3)
                        if !it.appName.isEmpty { Text(it.appName).font(.sy(12)).foregroundStyle(Sy.t3) }
                        Spacer()
                        if AudioArchive.url(it.audioFile) != nil {
                            AudioButtons(name: it.audioFile, playing: $playing)
                        }
                        if !it.finalText.isEmpty {
                            Button("Copiar") {
                                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(it.finalText, forType: .string)
                            }.buttonStyle(.borderless)
                        }
                    }
                    if it.finalText.isEmpty {
                        Text(it.cleanupEngine).font(.sy(13)).foregroundStyle(Sy.t3)
                    } else {
                        Text(it.finalText).font(.sy(13)).textSelection(.enabled)
                    }
                    Text("\(it.transcriptionEngine) · \(it.cleanupEngine) · " + (it.transcribeSeconds > 0 ? "transcrição \(Self.secs(it.transcribeSeconds)), " : "") + "total \(Self.secs(it.processingSeconds))" + (it.costUSD > 0 ? " · \(Self.usd(it.costUSD))" : ""))
                        .font(.sy(10.5)).foregroundStyle(Sy.t4)
                }
                .padding(.vertical, 4)
            }
            if all.count > pageSize {
                HStack {
                    Button("Anterior") { page = current - 1 }.disabled(current == 0)
                    Spacer()
                    Text("Página \(current + 1) de \(pages) · \(all.count) ditados").font(.sy(12)).foregroundStyle(Sy.t3)
                    Spacer()
                    Button("Seguinte") { page = current + 1 }.disabled(current >= pages - 1)
                }
            }
        }
        Card(title: "DEFINIÇÕES") {
            Toggle("Guardar histórico", isOn: $s.keepHistory)
            Stepper("Apagar ao fim de \(s.historyRetentionDays) dias", value: $s.historyRetentionDays, in: 1...365)
            Button("Apagar todo o histórico", role: .destructive) { DataStore.shared.clearHistory(); page = 0 }

        }
    }
}

extension HistoryPane {
    static func median(_ v: [Double]) -> Double {
        let s = v.filter { $0 > 0 }.sorted()
        guard !s.isEmpty else { return 0 }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
    static func secs(_ v: Double) -> String { v > 0 ? String(format: "%.1f s", v).replacingOccurrences(of: ".", with: ",") : "sem dados" }
    static func usd(_ v: Double) -> String {
        let f = v >= 0.01 ? "%.2f $" : "%.4f $"
        return String(format: f, v).replacingOccurrences(of: ".", with: ",")
    }
}

private struct Stat: View {
    let label: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.sy(11)).foregroundStyle(Sy.t3)
            Text(value).font(.sy(15, .semibold)).monospacedDigit()
        }
    }
}

// MARK: Áudios

/// Todos os áudios guardados (últimas 24 h por omissão), com o texto que saiu de cada um.
struct AudiosPane: View {
    @ObservedObject var s = Settings.shared
    @Query(sort: \HistoryEntry.date, order: .reverse) private var items: [HistoryEntry]
    @State private var files: [URL] = []
    @State private var playing = ""

    var body: some View {
        PaneHeader(title: "Áudios", subtitle: "O que disseste, guardado só neste Mac e apagado ao fim de \(s.audioRetentionHours) h. Serve para ouvir ou descarregar quando um ditado sai mal.")
        Card(title: "\(files.count) ÁUDIOS") {
            if files.isEmpty {
                Text(s.keepAudio ? "Ainda não há áudios. O próximo ditado aparece aqui." : "A gravação de áudio está desligada.")
                    .foregroundStyle(Sy.t3).font(.sy(12.5))
            }
            ForEach(files, id: \.self) { u in
                let name = u.lastPathComponent
                let entry = items.first { $0.audioFile == name }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(Self.when(u)).font(.sy(12)).foregroundStyle(Sy.t3)
                        if let e = entry, !e.appName.isEmpty { Text(e.appName).font(.sy(12)).foregroundStyle(Sy.t3) }
                        if let e = entry { Text(String(format: "%.0f s", e.audioSeconds)).font(.sy(12)).foregroundStyle(Sy.t3) }
                        Spacer()
                        AudioButtons(name: name, playing: $playing)
                    }
                    if let e = entry {
                        Text(e.finalText.isEmpty ? e.cleanupEngine : e.finalText).font(.sy(12.5)).lineLimit(2)
                            .foregroundStyle(e.finalText.isEmpty ? Sy.t3 : Sy.t1)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        Card(title: "DEFINIÇÕES") {
            Toggle("Guardar o áudio dos ditados", isOn: $s.keepAudio)
            Stepper("Apagar os áudios ao fim de \(s.audioRetentionHours) h", value: $s.audioRetentionHours, in: 1...168)
            Button("Abrir a pasta dos áudios") { NSWorkspace.shared.open(AudioArchive.folder) }
        }
        .onAppear(perform: reload)
        .onReceive(Timer.publish(every: 3, on: .main, in: .common).autoconnect()) { _ in reload() }
    }

    private func reload() {
        let fm = FileManager.default
        files = ((try? fm.contentsOfDirectory(at: AudioArchive.folder, includingPropertiesForKeys: [.creationDateKey])) ?? [])
            .filter { ["m4a", "wav"].contains($0.pathExtension) && !$0.lastPathComponent.hasPrefix("reuniao_") }
            .sorted { (Self.date($0) ?? .distantPast) > (Self.date($1) ?? .distantPast) }
    }

    private static func date(_ u: URL) -> Date? { try? u.resourceValues(forKeys: [.creationDateKey]).creationDate }
    private static func when(_ u: URL) -> String {
        guard let d = date(u) else { return "" }
        return d.formatted(date: Calendar.current.isDateInToday(d) ? .omitted : .abbreviated, time: .shortened)
    }
}

/// Play (ou parar) e descarregar, só com ícones.
private struct AudioButtons: View {
    let name: String
    @Binding var playing: String
    var body: some View {
        HStack(spacing: 10) {
            Button { AudioArchive.togglePlay(name); playing = AudioArchive.nowPlaying } label: {
                Image(systemName: playing == name ? "stop.fill" : "play.fill").font(.system(size: 13))
            }
            .buttonStyle(.borderless)
            .help(playing == name ? "Parar" : "Ouvir")
            .accessibilityLabel(playing == name ? "Parar" : "Ouvir")
            Button { AudioArchive.saveCopy(name) } label: {
                Image(systemName: "arrow.down.circle").font(.system(size: 14))
            }
            .buttonStyle(.borderless)
            .help("Descarregar o áudio")
            .accessibilityLabel("Descarregar o áudio")
        }
        .foregroundStyle(Sy.t2)
        // Quando o áudio acaba, o ícone volta a play.
        .onReceive(Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()) { _ in
            if playing == name, AudioArchive.nowPlaying != name { playing = "" }
        }
    }
}

// MARK: Permissões

struct PermissionsPane: View {
    @State private var mic = Permissions.microphone
    @State private var ax = Permissions.accessibility
    @State private var tapOK = DictationController.shared.hotkeys.isInstalled
    let timer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        PaneHeader(title: "Permissões", subtitle: "O que a app precisa para funcionar.")
        Card(title: "MICROFONE") {
            StatusLine(ok: mic == .authorized, text: mic == .authorized ? "Autorizado" : "Por autorizar")
            if mic != .authorized {
                Button(mic == .notDetermined ? "Autorizar microfone" : "Abrir definições") {
                    if mic == .notDetermined { Task { _ = await Permissions.requestMicrophone(); mic = Permissions.microphone } }
                    else { Permissions.openSettings("Privacy_Microphone") }
                }
            }
        }
        Card(title: "ACESSIBILIDADE") {
            StatusLine(ok: ax, text: ax ? "Autorizado" : "Por autorizar")
            Text("Necessária para o atalho global, ler o contexto e colar o texto.").font(.sy(12.5)).foregroundStyle(Sy.t3)
            if !ax {
                Button("Autorizar acessibilidade") { Permissions.requestAccessibility(); Permissions.openSettings("Privacy_Accessibility") }
            }
            StatusLine(ok: tapOK, text: tapOK ? "Atalho de teclado ativo" : "Atalho ainda inativo (fica ativo assim que a acessibilidade for autorizada)")
        }
        .onReceive(timer) { _ in
            mic = Permissions.microphone
            ax = Permissions.accessibility
            if ax && !DictationController.shared.hotkeys.isInstalled { _ = DictationController.shared.hotkeys.install() }
            tapOK = DictationController.shared.hotkeys.isInstalled
        }
    }
}
