import AppKit
import Carbon.HIToolbox

/// Teclas modificadoras com lado (esquerda/direita), para atalhos como "Option direita" sozinha.
struct ModifierKeys: OptionSet, Codable, Hashable {
    let rawValue: UInt16
    static let fn = ModifierKeys(rawValue: 1 << 0)
    static let leftControl = ModifierKeys(rawValue: 1 << 1)
    static let rightControl = ModifierKeys(rawValue: 1 << 2)
    static let leftOption = ModifierKeys(rawValue: 1 << 3)
    static let rightOption = ModifierKeys(rawValue: 1 << 4)
    static let leftShift = ModifierKeys(rawValue: 1 << 5)
    static let rightShift = ModifierKeys(rawValue: 1 << 6)
    static let leftCommand = ModifierKeys(rawValue: 1 << 7)
    static let rightCommand = ModifierKeys(rawValue: 1 << 8)

    /// Bits dependentes do dispositivo (IOKit NX_DEVICE*KEYMASK) dizem qual dos lados está premido.
    init(flags: CGEventFlags) {
        var m: ModifierKeys = []
        let r = flags.rawValue
        if flags.contains(.maskSecondaryFn) { m.insert(.fn) }
        if r & 0x0000_0001 != 0 { m.insert(.leftControl) }
        if r & 0x0000_2000 != 0 { m.insert(.rightControl) }
        if r & 0x0000_0020 != 0 { m.insert(.leftOption) }
        if r & 0x0000_0040 != 0 { m.insert(.rightOption) }
        if r & 0x0000_0002 != 0 { m.insert(.leftShift) }
        if r & 0x0000_0004 != 0 { m.insert(.rightShift) }
        if r & 0x0000_0008 != 0 { m.insert(.leftCommand) }
        if r & 0x0000_0010 != 0 { m.insert(.rightCommand) }
        // Se o dispositivo não reportar o lado, assume o esquerdo.
        if flags.contains(.maskControl) && m.isDisjoint(with: [.leftControl, .rightControl]) { m.insert(.leftControl) }
        if flags.contains(.maskAlternate) && m.isDisjoint(with: [.leftOption, .rightOption]) { m.insert(.leftOption) }
        if flags.contains(.maskShift) && m.isDisjoint(with: [.leftShift, .rightShift]) { m.insert(.leftShift) }
        if flags.contains(.maskCommand) && m.isDisjoint(with: [.leftCommand, .rightCommand]) { m.insert(.leftCommand) }
        self = m
    }

    init(rawValue: UInt16) { self.rawValue = rawValue }

    var names: [String] {
        var n: [String] = []
        if contains(.fn) { n.append("fn") }
        func pair(_ l: ModifierKeys, _ r: ModifierKeys, _ name: String) {
            if contains(l) && contains(r) { n.append("\(name) (ambos)") }
            else if contains(l) { n.append(name) }
            else if contains(r) { n.append("\(name) direita") }
        }
        pair(.leftControl, .rightControl, "Control")
        pair(.leftOption, .rightOption, "Option")
        pair(.leftShift, .rightShift, "Shift")
        pair(.leftCommand, .rightCommand, "Command")
        return n
    }
}

/// Um atalho: só modificadoras (ex.: fn, Option direita, fn + Control) ou modificadoras + uma tecla.
struct Shortcut: Codable, Equatable {
    var modifiers: ModifierKeys
    var keyCode: Int64?

    var isModifierOnly: Bool { keyCode == nil }
    var isEmpty: Bool { modifiers.isEmpty && keyCode == nil }

    var displayName: String {
        var parts = modifiers.names
        if let k = keyCode { parts.append(Shortcut.keyName(k)) }
        return parts.isEmpty ? "Nenhum" : parts.joined(separator: " + ")
    }

    static let defaultDictation = Shortcut(modifiers: .fn, keyCode: nil)
    static let defaultCommand = Shortcut(modifiers: [.fn, .leftControl], keyCode: nil)

    static func keyName(_ code: Int64) -> String {
        let names: [Int: String] = [
            kVK_Space: "Espaço", kVK_Return: "Enter", kVK_Tab: "Tab", kVK_Escape: "Esc", kVK_Delete: "Apagar",
            kVK_ForwardDelete: "Apagar à frente", kVK_CapsLock: "Caps Lock", kVK_LeftArrow: "Seta esquerda",
            kVK_RightArrow: "Seta direita", kVK_UpArrow: "Seta cima", kVK_DownArrow: "Seta baixo", kVK_Home: "Home",
            kVK_End: "End", kVK_PageUp: "Page Up", kVK_PageDown: "Page Down", kVK_Help: "Help",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7",
            kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13",
            kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
        ]
        if let n = names[Int(code)] { return n }
        if let c = TextInserter.character(for: CGKeyCode(code)) { return c.uppercased() }
        return "Tecla \(code)"
    }

    /// Códigos das teclas modificadoras (chegam como flagsChanged, nunca como keyDown).
    static let modifierKeyCodes: Set<Int64> = [Int64(kVK_Command), Int64(kVK_RightCommand), Int64(kVK_Shift), Int64(kVK_RightShift),
                                              Int64(kVK_Option), Int64(kVK_RightOption), Int64(kVK_Control), Int64(kVK_RightControl),
                                              Int64(kVK_Function), 179]
}

enum ShortcutActivation: String, Codable, CaseIterable, Identifiable {
    case hold, toggle
    var id: String { rawValue }
    var label: String { self == .hold ? "Manter premido" : "Carregar para começar e para acabar" }
}

enum ShortcutAction: String, CaseIterable, Identifiable {
    case dictation, handsFree, command
    var id: String { rawValue }
    var title: String {
        switch self {
        case .dictation: return "Ditar"
        case .handsFree: return "Ditar (segundo atalho)"
        case .command: return "Modo comando"
        }
    }
    var mode: DictationMode { self == .command ? .command : .pushToTalk }
}

/// Um atalho configurado: teclas, se está ligado, e como ativa.
struct ShortcutBinding: Codable, Equatable {
    var shortcut: Shortcut
    var enabled: Bool
    var activation: ShortcutActivation

    static let defaults: [ShortcutAction: ShortcutBinding] = [
        // Configuração do Nico: § para ditar e Command esquerdo + § para o modo comando, ambos carregar para começar e acabar.
        .dictation: ShortcutBinding(shortcut: Shortcut(modifiers: [], keyCode: 10), enabled: true, activation: .toggle),
        .handsFree: ShortcutBinding(shortcut: Shortcut(modifiers: [], keyCode: 10), enabled: false, activation: .toggle),
        .command: ShortcutBinding(shortcut: Shortcut(modifiers: .leftCommand, keyCode: 10), enabled: true, activation: .toggle),
    ]
}
