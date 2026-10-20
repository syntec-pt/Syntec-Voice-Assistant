import AppKit
import ApplicationServices

/// Tokens independentes: o fim atrasado de um ditado não liberta o microfone do seguinte.
final class MeetingMicState: @unchecked Sendable {
    private let lock = NSLock()
    private var sessions = Set<UUID>()
    private var owned = false
    @discardableResult func begin(_ id: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }; return sessions.insert(id).inserted
    }
    @discardableResult func end(_ id: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }; return sessions.remove(id) != nil
    }
    var wantsMute: Bool { lock.lock(); defer { lock.unlock() }; return !sessions.isEmpty }
    var shouldRestore: Bool { lock.lock(); defer { lock.unlock() }; return sessions.isEmpty && owned }
    func didMute() { lock.lock(); owned = true; lock.unlock() }
    func didRestore() { lock.lock(); owned = false; lock.unlock() }
}

/// Nunca ativa uma app nem envia teclas. A árvore AX e a lease só vivem nesta fila.
final class MeetingMicrophoneMute: @unchecked Sendable {
    static let shared = MeetingMicrophoneMute()
    private let state = MeetingMicState()
    private let lane = AudioOperationQueue("reunião-mic")
    private var release: (() -> Bool)?
    private let mute: () -> (() -> Bool)?
    init(mute: @escaping () -> (() -> Bool)? = {
        guard let target = MeetingMicAX.mute() else { return nil }
        return { MeetingMicAX.restore(target) }
    }) { self.mute = mute }

    func begin(_ id: UUID) { if state.begin(id) { reconcile() } }
    func end(_ id: UUID) { if state.end(id) { reconcile() } }
    private func reconcile() {
        Task {
            do {
                try await lane.run(timeout: 1.5, alwaysRun: true) {
                    if self.state.wantsMute, self.release == nil {
                        self.release = self.mute()
                        if self.release != nil { self.state.didMute() }
                    }
                    if self.state.shouldRestore, let release = self.release {
                        if release() {
                            self.release = nil; self.state.didRestore()
                        }
                    }
                }
            } catch { DiagLog.write("reunião-mic: não encontrado (app, tempo-limite)") }
        }
    }
}

enum MeetingMicAX {
    struct Target {
        let app: AXUIElement
        let container: AXUIElement
        let name: String
        let url: String?
    }
    enum MicrophoneState { case on, off }

    static func microphoneState(_ text: String) -> MicrophoneState? {
        let value = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pt_PT"))
        let off = ["unmute audio", "unmute my audio", "ativar audio", "activar audio", "turn on microphone", "ativar microfone", "activar microfone", "ativar o microfone", "activar o microfone", "reativar microfone"]
        let on = ["mute audio", "mute my audio", "desativar audio", "desactivar audio", "turn off microphone", "desativar microfone", "desactivar microfone", "desativar o microfone", "desactivar o microfone"]
        // Limite de palavra impede confundir 'unmute' com 'mute' ou 'desativar' com 'ativar'.
        func matches(_ phrases: [String]) -> Bool {
            phrases.contains { value.range(of: "^" + NSRegularExpression.escapedPattern(for: $0) + "(?:$|[\\s(])", options: .regularExpression) != nil }
        }
        if matches(off) { return .off }
        if matches(on) { return .on }
        return nil
    }
    static func isMeetURL(_ value: String) -> Bool {
        value.range(of: "^https://meet\\.google\\.com/[a-z]{3}-[a-z]{4}-[a-z]{3}(?:[/?#].*)?$", options: .regularExpression) != nil
    }
    private static func attribute<T>(_ element: AXUIElement, _ key: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value as? T
    }
    private static func text(_ element: AXUIElement) -> String {
        let title: String = attribute(element, kAXTitleAttribute) ?? ""
        let description: String = attribute(element, kAXDescriptionAttribute) ?? ""
        return microphoneState(title) != nil ? title : description
    }
    /// Só a aba exposta pela janela. Não seleciona separadores nem abre menus.
    private static func find(_ root: AXUIElement, until deadline: Double,
                             match: (AXUIElement) -> Bool) -> AXUIElement? {
        var pending = [root], visited = 0
        while let item = pending.popLast(), visited < 2500,
              ProcessInfo.processInfo.systemUptime < deadline {
            visited += 1
            AXUIElementSetMessagingTimeout(item, 0.08)
            let hidden: Bool = attribute(item, "AXHidden") ?? false
            if hidden { continue }
            if match(item) { return item }
            let children: [AXUIElement] = attribute(item, kAXChildrenAttribute) ?? []
            pending.append(contentsOf: children.reversed())
        }
        return nil
    }
    private static func button(_ root: AXUIElement, until deadline: Double) -> AXUIElement? {
        find(root, until: deadline) { element in
            let role: String = attribute(element, kAXRoleAttribute) ?? ""
            let enabled: Bool = attribute(element, kAXEnabledAttribute) ?? true
            return enabled && ["AXButton", "AXMenuItem"].contains(role) && microphoneState(text(element)) != nil
        }
    }
    private static func press(_ element: AXUIElement, state: MicrophoneState, until deadline: Double) -> Bool {
        guard ProcessInfo.processInfo.systemUptime < deadline,
              microphoneState(text(element)) == state else { return false }
        return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }
    static func mute() -> Target? {
        dispatchPrecondition(condition: .notOnQueue(.main))
        let deadline = ProcessInfo.processInfo.systemUptime + 1.25
        var foundApp = false
        // Só procura numa app que esteja a usar o microfone: sem chamada, não liga a acessibilidade do Chrome.
        let inputs = try? MeetingAudioProcesses.inputBundleIDs()
        // Browsers Chromium: mesma árvore AX do Meet e áudio num helper com o mesmo prefixo.
        let targets = [("us.zoom.xos", "Zoom"), ("com.google.Chrome", "Meet"), ("com.brave.Browser", "Meet"),
                       ("company.thebrowser.Browser", "Meet"), ("com.microsoft.edgemac", "Meet")]
        for (id, name) in targets {
            if let inputs, !inputs.contains(where: { $0 == id || $0.hasPrefix(id + ".") }) { continue }
            for process in NSRunningApplication.runningApplications(withBundleIdentifier: id) {
                foundApp = true
                let app = AXUIElementCreateApplication(process.processIdentifier)
                AXUIElementSetMessagingTimeout(app, 0.08)
                var roots: [(AXUIElement, String?)] = []
                if name == "Zoom" {
                    if let menu: AXUIElement = attribute(app, kAXMenuBarAttribute) { roots.append((menu, nil)) }
                    let windows: [AXUIElement] = attribute(app, kAXWindowsAttribute) ?? []
                    roots += windows.map { ($0, nil) }
                } else {
                    AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
                    AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
                    let windows: [AXUIElement] = attribute(app, kAXWindowsAttribute) ?? []
                    for window in windows {
                        if let web = find(window, until: deadline, match: { element in
                            let role: String = attribute(element, kAXRoleAttribute) ?? ""
                            let url: URL? = attribute(element, "AXURL")
                            let raw: String = attribute(element, "AXURL") ?? url?.absoluteString ?? ""
                            return role == "AXWebArea" && isMeetURL(raw)
                        }) {
                            let url: URL? = attribute(web, "AXURL")
                            let raw: String = attribute(web, "AXURL") ?? url?.absoluteString ?? ""
                            roots.append((web, raw))
                        }
                    }
                }
                var alreadyOff = false
                for (root, url) in roots {
                    guard let mic = button(root, until: deadline) else { continue }
                    if microphoneState(text(mic)) == .off {
                        DiagLog.write("reunião-mic: já estava desligado"); alreadyOff = true; continue
                    }
                    if press(mic, state: .on, until: deadline) {
                        DiagLog.write("reunião-mic: desligado (\(name))")
                        return Target(app: app, container: root, name: name, url: url)
                    }
                }
                if !alreadyOff { DiagLog.write("reunião-mic: não encontrado (\(name))") }
            }
        }
        if !foundApp {
            let using = inputs.map { $0.sorted().joined(separator: ", ") } ?? "desconhecido"
            DiagLog.write("reunião-mic: não encontrado (Zoom e Meet; microfone em uso por: \(using))")
        }
        return nil
    }
    static func restore(_ target: Target) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + 1.25
        if let expected = target.url {
            let url: URL? = attribute(target.container, "AXURL")
            let raw: String = attribute(target.container, "AXURL") ?? url?.absoluteString ?? ""
            guard raw == expected else { DiagLog.write("reunião-mic: não encontrado (Meet)"); return false }
        }
        guard let mic = button(target.container, until: deadline) else {
            DiagLog.write("reunião-mic: não encontrado (\(target.name))"); return false
        }
        // Se a pessoa já o ligou, não voltar a mudar o estado.
        if microphoneState(text(mic)) == .on { return true }
        guard press(mic, state: .off, until: deadline) else {
            DiagLog.write("reunião-mic: não encontrado (\(target.name))"); return false
        }
        DiagLog.write("reunião-mic: religado")
        return true
    }
}
