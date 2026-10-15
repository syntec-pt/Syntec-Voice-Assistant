import AppKit
import Carbon.HIToolbox

/// --test-hotkeys: simula sequências de teclas no monitor de atalhos e verifica o resultado.
@MainActor
enum HotkeyTests {
    final class Spy: HotkeyDelegate {
        var calls: [String] = []
        var isBusy: Bool { false }
        func hotkeyBegin(mode: DictationMode) { calls.append("begin:\(mode.rawValue)") }
        func hotkeySwitch(to mode: DictationMode) { calls.append("switch:\(mode.rawValue)") }
        func hotkeyEnd() { calls.append("end") }
        func hotkeyCancel() { calls.append("cancel") }
        func hotkeyEscape() { calls.append("escape") }
    }

    static let fn: UInt64 = CGEventFlags.maskSecondaryFn.rawValue
    static let lcmd: UInt64 = CGEventFlags.maskCommand.rawValue | 0x08
    static let lctrl: UInt64 = CGEventFlags.maskControl.rawValue | 0x01
    static let ropt: UInt64 = CGEventFlags.maskAlternate.rawValue | 0x40

    enum Step { case flags(Int, UInt64), down(Int, UInt64), up(Int, UInt64), wait(Double) }

    static func run() -> Bool {
        let sect = 10 // tecla §
        let cmdSect = Shortcut(modifiers: .leftCommand, keyCode: Int64(sect))
        func b(_ s: Shortcut, _ a: ShortcutActivation, _ on: Bool = true) -> ShortcutBinding { ShortcutBinding(shortcut: s, enabled: on, activation: a) }
        let base: [ShortcutAction: ShortcutBinding] = [
            .dictation: b(.defaultDictation, .hold), .handsFree: b(Shortcut(modifiers: .rightOption, keyCode: nil), .toggle), .command: b(.defaultCommand, .hold),
        ]
        var withCmdSect = base; withCmdSect[.command] = b(cmdSect, .hold)
        var cmdSectToggle = base; cmdSectToggle[.command] = b(cmdSect, .toggle)
        var dictToggle = base; dictToggle[.dictation] = b(.defaultDictation, .toggle)
        var dictOff = base; dictOff[.dictation] = b(.defaultDictation, .hold, false)
        let f = Int(kVK_Function), ctl = Int(kVK_Control), cmd = Int(kVK_Command), roptKey = Int(kVK_RightOption)

        let cases: [(String, [ShortcutAction: ShortcutBinding], [Step], [String], [Bool]?)] = [
            ("fn manter premido", base, [.flags(f, fn), .wait(0.35), .flags(f, 0)], ["begin:pushToTalk", "end"], nil),
            ("fn toque curto cancela", base, [.flags(f, fn), .wait(0.05), .flags(f, 0)], ["begin:pushToTalk", "cancel"], nil),
            ("fn + Espaço = mãos livres", base, [.flags(f, fn), .wait(0.3), .down(Int(kVK_Space), fn), .up(Int(kVK_Space), fn), .flags(f, 0), .wait(0.3), .flags(f, fn), .flags(f, 0)],
             ["begin:pushToTalk", "switch:handsFree", "end"], nil),
            ("fn e logo Control = comando", base, [.flags(f, fn), .wait(0.1), .flags(ctl, fn | lctrl), .wait(0.4), .flags(ctl, fn), .flags(f, 0)],
             ["begin:pushToTalk", "switch:command", "end"], nil),
            ("Control e depois fn = comando", base, [.flags(ctl, lctrl), .flags(f, fn | lctrl), .wait(0.4), .flags(f, lctrl), .flags(ctl, 0)], ["begin:command", "end"], nil),
            ("fn + seta não é ditado", base, [.flags(f, fn), .down(Int(kVK_LeftArrow), fn), .up(Int(kVK_LeftArrow), fn), .flags(f, 0)], ["begin:pushToTalk", "cancel"], nil),
            ("Esc a meio entrega o que foi ouvido", base, [.flags(f, fn), .wait(0.3), .down(Int(kVK_Escape), fn), .flags(f, 0)], ["begin:pushToTalk", "escape"], nil),
            ("Command+§ manter (larga § primeiro)", withCmdSect, [.flags(cmd, lcmd), .down(sect, lcmd), .wait(0.35), .up(sect, lcmd), .flags(cmd, 0)], ["begin:command", "end"], nil),
            ("Command+§ manter (larga Command primeiro)", withCmdSect, [.flags(cmd, lcmd), .down(sect, lcmd), .wait(0.35), .flags(cmd, 0), .up(sect, 0)], ["begin:command", "end"], nil),
            ("Command+§ engole as teclas", withCmdSect, [.flags(cmd, lcmd), .down(sect, lcmd), .down(sect, lcmd), .up(sect, lcmd), .flags(cmd, 0)], ["begin:command", "cancel"], [false, true, true, true, false]),
            ("Command+§ carregar/carregar", cmdSectToggle, [.flags(cmd, lcmd), .down(sect, lcmd), .up(sect, lcmd), .flags(cmd, 0), .wait(0.5), .flags(cmd, lcmd), .down(sect, lcmd), .up(sect, lcmd), .flags(cmd, 0)],
             ["begin:command", "end"], nil),
            ("fn em modo carregar/carregar", dictToggle, [.flags(f, fn), .flags(f, 0), .wait(0.5), .flags(f, fn), .flags(f, 0)], ["begin:handsFree", "end"], nil),
            ("Option direita (ditar 2, carregar)", base, [.flags(roptKey, HotkeyTests.ropt), .flags(roptKey, 0), .wait(0.3), .flags(roptKey, HotkeyTests.ropt), .flags(roptKey, 0)], ["begin:handsFree", "end"], nil),
            ("atalho desligado não faz nada", dictOff, [.flags(f, fn), .wait(0.3), .flags(f, 0)], [], nil),
            ("Command+V normal não é atalho", withCmdSect, [.flags(cmd, lcmd), .down(Int(kVK_ANSI_V), lcmd), .up(Int(kVK_ANSI_V), lcmd), .flags(cmd, 0)], [], [false, false, false, false]),
        ]

        var allOK = true
        for (name, binds, steps, expected, expectedSwallow) in cases {
            let m = HotkeyMonitor()
            let spy = Spy()
            m.delegate = spy
            m.bindingsOverride = binds
            var swallowed: [Bool] = []
            for st in steps {
                switch st {
                case .wait(let s): Thread.sleep(forTimeInterval: s)
                case .flags(let code, let flags):
                    let e = CGEvent(source: nil)!
                    e.type = .flagsChanged
                    e.flags = CGEventFlags(rawValue: flags)
                    e.setIntegerValueField(.keyboardEventKeycode, value: Int64(code))
                    swallowed.append(m.handle(type: .flagsChanged, event: e))
                case .down(let code, let flags), .up(let code, let flags):
                    var isDown = false
                    if case .down = st { isDown = true }
                    let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: isDown)!
                    e.flags = CGEventFlags(rawValue: flags)
                    swallowed.append(m.handle(type: isDown ? .keyDown : .keyUp, event: e))
                }
            }
            var ok = spy.calls == expected
            if let es = expectedSwallow, es != swallowed { ok = false }
            allOK = allOK && ok
            print("\(ok ? "OK   " : "FALHA") \(name): \(spy.calls)\(ok ? "" : " (esperado \(expected)) engolidos=\(swallowed)")")
        }
        print(allOK ? "TODOS OS TESTES PASSARAM" : "HÁ TESTES A FALHAR")
        return allOK
    }
}
