import AppKit
import Carbon.HIToolbox

enum DictationMode: String { case pushToTalk, handsFree, command }

@MainActor
protocol HotkeyDelegate: AnyObject {
    var isBusy: Bool { get }
    func hotkeyBegin(mode: DictationMode)
    func hotkeySwitch(to mode: DictationMode)
    func hotkeyEnd()
    func hotkeyCancel()
    /// Esc a meio da gravação: o ditado decide se cola o que já ouviu ou se cancela.
    func hotkeyEscape()
}

/// Event tap global com atalhos configuráveis.
///
/// Cada atalho (Ditar, Ditar 2, Comando) pode estar ligado ou desligado e ativar de duas formas:
/// - Manter premido: grava enquanto as teclas estão premidas.
/// - Carregar para começar e acabar: carrega uma vez para começar, outra vez para terminar.
/// Com "manter premido" e atalho só de modificadoras, Espaço a meio passa a mãos livres. Esc a meio termina e cola
/// o que foi ouvido; um segundo Esc, enquanto processa, cancela.
/// Só o código das teclas é lido; os caracteres escritos nunca são registados.
@MainActor
final class HotkeyMonitor {
    weak var delegate: HotkeyDelegate?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    var paused = false

    private struct Active {
        var action: ShortcutAction
        var binding: ShortcutBinding
        var startedAt: Date
        var latched: Bool          // true = só termina com nova pressão (modo carregar, ou Espaço a meio)
        var pressed: Bool          // as teclas do atalho ainda estão premidas
    }
    private var mods: ModifierKeys = []
    private var active: Active?
    private let minHold: TimeInterval = 0.25

    private var recorder: ((Shortcut?) -> Void)?
    private var recordMaxMods: ModifierKeys = []
    private var loggedFirstEvent = false

    /// Para testes: lê os atalhos daqui em vez das definições.
    var bindingsOverride: [ShortcutAction: ShortcutBinding]?

    var isInstalled: Bool { tap != nil }

    func install() -> Bool {
        if tap != nil { return true }
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: CGEventMask(mask), callback: hotkeyTapCallback, userInfo: refcon) else {
            DiagLog.write("event tap: falhou a criar (AX=\(AXIsProcessTrusted()))")
            return false
        }
        DiagLog.write("event tap: criado")
        tap = t
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        return true
    }

    func reenable() { if let tap { CGEvent.tapEnable(tap: tap, enable: true) } }

    /// O ditado terminou por outra via (erro, cancelamento pela interface).
    func reset() { active = nil }

    func recordShortcut(_ done: @escaping (Shortcut?) -> Void) { recorder = done; recordMaxMods = [] }
    func cancelRecording() { recorder?(nil); recorder = nil }

    private func binding(_ a: ShortcutAction) -> ShortcutBinding {
        bindingsOverride?[a] ?? Settings.shared.binding(a)
    }

    private var enabledBindings: [(ShortcutAction, ShortcutBinding)] {
        // Comando primeiro: é o atalho mais específico quando partilha teclas com o de ditar.
        [ShortcutAction.command, .handsFree, .dictation].compactMap { a in
            let b = binding(a)
            return b.enabled && !b.shortcut.isEmpty ? (a, b) : nil
        }
    }

    // MARK: Eventos

    func handle(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { reenable(); return false }
        if event.getIntegerValueField(.eventSourceUserData) == SyntheticEvent.marker { return false }
        if !loggedFirstEvent { loggedFirstEvent = true; DiagLog.write("event tap: primeiro evento recebido") }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        let previousMods = mods
        if type == .flagsChanged { mods = ModifierKeys(flags: event.flags) }

        if recorder != nil { return handleRecording(type: type, code: code) }
        guard !paused, let delegate else { return false }
        let isRepeat = type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        // Esc a meio da gravação: um Esc por engano não pode perder o que já foi dito.
        if type == .keyDown, code == Int64(kVK_Escape), active != nil {
            active = nil
            DiagLog.write("atalho: Esc a meio da gravação")
            delegate.hotkeyEscape()
            return true
        }

        // Esc também cancela enquanto o ditado está a ser processado.
        if type == .keyDown, code == Int64(kVK_Escape), active == nil, delegate.isBusy {
            DiagLog.write("atalho: processamento cancelado com Esc")
            delegate.hotkeyCancel()
            return true
        }

        // 1. Atalho ativo: verificar se foi largado ou premido de novo.
        if var a = active {
            let sc = a.binding.shortcut
            let pressedNow = isPress(sc, type: type, code: code, previousMods: previousMods, isRepeat: isRepeat)
            let releasedNow = isRelease(sc, type: type, code: code)
            let swallow = !sc.isModifierOnly && sc.keyCode == code && (type == .keyDown || type == .keyUp)

            if releasedNow && a.pressed {
                released(a)
                return swallow
            }
            if pressedNow && !a.pressed {
                // Nova pressão do mesmo atalho com gravação "carregar para começar e acabar": termina.
                active = nil
                DiagLog.write("atalho: premido outra vez, a terminar")
                delegate.hotkeyEnd()
                return swallow
            }
            if swallow { return true } // repetição automática da tecla do atalho

            // Passar de ditar para comando (ex.: fn e logo a seguir Control).
            if a.action != .command, !a.latched, Date().timeIntervalSince(a.startedAt) < 0.6 {
                let c = binding(.command)
                if c.enabled, isPress(c.shortcut, type: type, code: code, previousMods: previousMods, isRepeat: isRepeat) {
                    active = Active(action: .command, binding: c, startedAt: a.startedAt, latched: c.activation == .toggle, pressed: true)
                    DiagLog.write("atalho: passou a modo comando")
                    delegate.hotkeySwitch(to: .command)
                    armWatchdog()
                    return !c.shortcut.isModifierOnly
                }
            }
            if type == .keyDown, a.pressed, !a.latched, sc.isModifierOnly {
                if code == Int64(kVK_Space), a.action != .command {
                    a.latched = true
                    active = a
                    DiagLog.write("atalho: Espaço, passou a mãos livres")
                    delegate.hotkeySwitch(to: .handsFree)
                    return true
                }
                // fn + seta/apagar e afins são atalhos normais do macOS: não é ditado.
                active = nil
                DiagLog.write("atalho: outra tecla com o atalho premido, cancelado")
                delegate.hotkeyCancel()
                return false
            }
            return false
        }

        // 2. Nada ativo: algum atalho foi premido?
        guard !isRepeat else { return false }
        for (action, b) in enabledBindings where isPress(b.shortcut, type: type, code: code, previousMods: previousMods, isRepeat: isRepeat) {
            guard !delegate.isBusy else { DiagLog.write("atalho: ignorado, ainda a processar"); return false }
            active = Active(action: action, binding: b, startedAt: Date(), latched: b.activation == .toggle, pressed: true)
            DiagLog.write("atalho: \(action.rawValue) (\(b.shortcut.displayName), \(b.activation.rawValue))")
            delegate.hotkeyBegin(mode: b.activation == .toggle && action != .command ? .handsFree : action.mode)
            armWatchdog()
            return !b.shortcut.isModifierOnly
        }
        return false
    }

    private func released(_ a: Active) {
        var a = a
        a.pressed = false
        active = a
        guard !a.latched else { return }
        active = nil
        if Date().timeIntervalSince(a.startedAt) < minHold {
            DiagLog.write("atalho: toque curto, cancelado")
            delegate?.hotkeyCancel()
        } else {
            DiagLog.write("atalho: largado, a terminar")
            delegate?.hotkeyEnd()
        }
    }

    // MARK: Rede de segurança
    // Alguns atalhos do sistema (ex.: Command + §, que alterna janelas) "comem" o evento de largar a tecla.
    // Enquanto um atalho está premido, confirma o estado real do teclado.
    private var watchdog: Timer?

    private func armWatchdog() {
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, let a = self.active, a.pressed, self.bindingsOverride == nil else { t.invalidate(); return }
                let sc = a.binding.shortcut
                let still: Bool
                if let code = sc.keyCode {
                    still = CGEventSource.keyState(.hidSystemState, key: CGKeyCode(code))
                } else {
                    still = ModifierKeys(flags: CGEventSource.flagsState(.hidSystemState)).isSuperset(of: sc.modifiers)
                }
                if !still {
                    DiagLog.write("atalho: largar detetado pela rede de segurança")
                    self.mods = ModifierKeys(flags: CGEventSource.flagsState(.hidSystemState))
                    self.released(a)
                    t.invalidate()
                }
            }
        }
    }

    /// O atalho acabou de ficar premido com este evento.
    private func isPress(_ sc: Shortcut, type: CGEventType, code: Int64, previousMods: ModifierKeys, isRepeat: Bool) -> Bool {
        if sc.isModifierOnly {
            return type == .flagsChanged && mods == sc.modifiers && previousMods != sc.modifiers
        }
        return type == .keyDown && !isRepeat && code == sc.keyCode && mods == sc.modifiers
    }

    /// O atalho deixou de estar premido com este evento.
    private func isRelease(_ sc: Shortcut, type: CGEventType, code: Int64) -> Bool {
        if sc.isModifierOnly { return type == .flagsChanged && !mods.isSuperset(of: sc.modifiers) }
        return type == .keyUp && code == sc.keyCode
    }

    private func handleRecording(type: CGEventType, code: Int64) -> Bool {
        switch type {
        case .flagsChanged:
            if mods.isEmpty {
                if !recordMaxMods.isEmpty { finishRecording(Shortcut(modifiers: recordMaxMods, keyCode: nil)) }
            } else {
                recordMaxMods.formUnion(mods)
            }
            return true
        case .keyDown:
            if code == Int64(kVK_Escape) && mods.isEmpty { finishRecording(nil); return true }
            finishRecording(Shortcut(modifiers: mods, keyCode: code))
            return true
        default:
            return true
        }
    }

    private func finishRecording(_ s: Shortcut?) {
        let r = recorder
        recorder = nil
        recordMaxMods = []
        r?(s)
    }
}

enum SyntheticEvent {
    /// Marca os eventos que a própria app gera, para o event tap os ignorar.
    static let marker: Int64 = 0x5359_4E54 // "SYNT"
}

private func hotkeyTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
    let swallow = MainActor.assumeIsolated { monitor.handle(type: type, event: event) }
    return swallow ? nil : Unmanaged.passUnretained(event)
}
