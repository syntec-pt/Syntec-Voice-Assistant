import SwiftUI
import AppKit

/// Sistema visual do Syntec HQ (valores de ~/Documents/Apps/syntec-hq-main/app/globals.css e DESIGN.md).
/// Noite é o modo de origem da marca; dia segue a mesma escada. Nada de cor escrita fora daqui.
enum Sy {
    private static func dyn(_ night: UInt32, _ day: UInt32, _ na: CGFloat = 1, _ da: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { ap in
            let dark = ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let v = dark ? night : day, a = dark ? na : da
            return NSColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: a)
        })
    }
    private static func hex(_ v: UInt32, _ a: CGFloat = 1) -> Color {
        Color(.sRGB, red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255, opacity: a)
    }

    // Superfícies
    static let n0 = dyn(0x000000, 0xF4F4F5)   // fundo da página
    static let n1 = dyn(0x0B0C0D, 0xFFFFFF)   // painel
    static let n2 = dyn(0x141516, 0xFFFFFF)   // cartão
    // Escada de texto: quatro níveis sólidos, zero opacidade
    static let t1 = dyn(0xF4F4F5, 0x050608)   // valor, nome
    static let t2 = dyn(0xC2C2C2, 0x3D3D3D)   // apoio ativo
    static let t3 = dyn(0x8B8F94, 0x6B7076)   // metadados, rótulos
    static let t4 = dyn(0x5F6368, 0x82898F)   // ícone em repouso, nunca dados
    // Véus e fios
    static let a1 = dyn(0xFFFFFF, 0x000000, 0.03, 0.025)
    static let a2 = dyn(0xFFFFFF, 0x000000, 0.05, 0.045)
    static let a3 = dyn(0xFFFFFF, 0x000000, 0.08, 0.07)
    static let l1 = dyn(0xFFFFFF, 0x000000, 0.07, 0.08)
    static let l2 = dyn(0xFFFFFF, 0x000000, 0.12, 0.13)
    // Marca e estados
    static let teal = hex(0x5FA6BC)            // azul gel, a marca
    static let cobre = hex(0xEB882E)           // laranja, o que está vivo
    static let bom = dyn(0x3EA77F, 0x1C8C6B)
    static let mau = dyn(0xD4634A, 0xB3402A)

    // A pílula flutua sobre qualquer app: usa sempre a paleta da noite.
    enum Night {
        static let n1 = hex(0x0B0C0D), n2 = hex(0x141516)
        static let t1 = hex(0xF4F4F5), t2 = hex(0xC2C2C2), t3 = hex(0x8B8F94), t4 = hex(0x5F6368)
        static let a2 = hex(0xFFFFFF, 0.05), a3 = hex(0xFFFFFF, 0.08)
        static let l1 = hex(0xFFFFFF, 0.07), l2 = hex(0xFFFFFF, 0.12)
        static let bom = hex(0x3EA77F), mau = hex(0xD4634A)
    }

    // Raios
    static let rLinha: CGFloat = 8, rCartao: CGFloat = 20, rCapsula: CGFloat = 32
    // Movimento
    static let medio = Animation.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.15)

    /// Geist, a tipografia da marca. Cinco tamanhos: 34 KPI, 26 título, 15 corpo, 12,5 apoio, 10,5 rótulo.
    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        Font.custom("Geist", size: size).weight(weight)
    }
}

extension Font {
    static func sy(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { Sy.font(size, weight) }
}

// MARK: Peças

/// Cartão: fio mais verniz, sem sombra, raio 20. Linhas de 40 px, zero separadores.
struct SyCard<Content: View>: View {
    var title: String = ""
    var trailing: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !title.isEmpty { SySectionTitle(title: title, trailing: trailing).padding(.bottom, 4) }
            Group(subviews: content) { subviews in
                ForEach(subviews) { sv in
                    sv.frame(minHeight: 36, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Sy.rCartao, style: .continuous).fill(Sy.a1).background(RoundedRectangle(cornerRadius: Sy.rCartao, style: .continuous).fill(Sy.n2)))
        .overlay(RoundedRectangle(cornerRadius: Sy.rCartao, style: .continuous).strokeBorder(Sy.l1, lineWidth: 1))
    }
}

/// Rótulo de secção: 10,5 px em maiúsculas espaçadas, contagem à direita.
struct SySectionTitle: View {
    let title: String
    var trailing: String? = nil
    var body: some View {
        HStack {
            Text(title.uppercased()).font(.sy(10.5, .medium)).tracking(1.2).foregroundStyle(Sy.t3)
            Spacer()
            if let trailing { Text(trailing).font(.sy(10.5, .medium)).monospacedDigit().foregroundStyle(Sy.t3) }
        }
    }
}

/// Cabeçalho da página: o único brilho do ecrã, na cor da marca.
struct SyPageShell: View {
    let eyebrow: String
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(eyebrow.uppercased()).font(.sy(10.5, .medium)).tracking(1.4).foregroundStyle(Sy.t3)
            Text(title).font(.sy(26, .regular)).foregroundStyle(Sy.t1)
            Text(subtitle).font(.sy(13)).foregroundStyle(Sy.t3).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 24).padding(.vertical, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: Sy.rCartao, style: .continuous).fill(Sy.n2)
                RadialGradient(colors: [Sy.teal.opacity(0.13), .clear], center: UnitPoint(x: 0.3, y: 0.0), startRadius: 0, endRadius: 360)
                    .clipShape(RoundedRectangle(cornerRadius: Sy.rCartao, style: .continuous))
            }
        )
        .overlay(RoundedRectangle(cornerRadius: Sy.rCartao, style: .continuous).strokeBorder(Sy.l1, lineWidth: 1))
    }
}

/// Cápsula de ação (.sy-cap): véu a2, fio l2, texto t2; hover a3 + fio t4 + texto t1.
struct SyCapStyle: ButtonStyle {
    var square = false
    func makeBody(configuration: Configuration) -> some View { SyCapBody(configuration: configuration, square: square) }
    private struct SyCapBody: View {
        let configuration: ButtonStyleConfiguration
        let square: Bool
        @State private var hover = false
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            let active = (hover || configuration.isPressed) && enabled
            configuration.label
                .font(.sy(12.5, .medium))
                .foregroundStyle(configuration.role == .destructive ? Sy.mau : (active ? Sy.t1 : Sy.t2))
                .padding(.horizontal, 12).frame(minHeight: 28)
                .background(RoundedRectangle(cornerRadius: square ? Sy.rLinha : Sy.rCapsula, style: .continuous).fill(active ? Sy.a3 : Sy.a2))
                .overlay(RoundedRectangle(cornerRadius: square ? Sy.rLinha : Sy.rCapsula, style: .continuous).strokeBorder(active ? Sy.t4 : Sy.l2, lineWidth: 1))
                .opacity(enabled ? 1 : 0.45)
                .contentShape(Rectangle())
                .onHover { hover = $0 }
                .animation(Sy.medio, value: active)
        }
    }
}

/// Botão primário (.sy-botao-cheio): t1 de fundo, n0 de letra.
struct SyFilledStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.sy(12.5, .semibold))
            .foregroundStyle(Sy.n0)
            .padding(.horizontal, 14).frame(minHeight: 28)
            .background(RoundedRectangle(cornerRadius: Sy.rLinha, style: .continuous).fill(configuration.isPressed ? Sy.t2 : Sy.t1))
    }
}

/// Interruptor com o rótulo à esquerda e o switch à direita, na cor da marca.
struct SyToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label.font(.sy(13)).foregroundStyle(Sy.t1)
            Spacer(minLength: 12)
            Toggle("", isOn: configuration.$isOn).labelsHidden().toggleStyle(.switch).tint(Sy.teal).controlSize(.small)
        }
    }
}

/// Rótulo à esquerda, valor à direita.
struct SyLabeledStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label.font(.sy(13)).foregroundStyle(Sy.t1)
            Spacer(minLength: 12)
            configuration.content
        }
    }
}

/// Seletor (pop-up) com o rótulo à esquerda.
struct SyPicker<Value: Hashable, Options: View>: View {
    let title: String
    @Binding var selection: Value
    @ViewBuilder var options: Options
    init(_ title: String, selection: Binding<Value>, @ViewBuilder options: () -> Options) {
        self.title = title; self._selection = selection; self.options = options()
    }
    var body: some View {
        LabeledContent(title) {
            Picker(title, selection: $selection) { options }.labelsHidden().pickerStyle(.menu).fixedSize()
        }
    }
}

/// Campo de texto (.sy-campo): véu a1, fio l1, fio t4 com foco.
struct SyField: View {
    let title: String
    @Binding var text: String
    var prompt: String = ""
    @FocusState private var focused: Bool
    init(_ title: String, text: Binding<String>, prompt: String = "") { self.title = title; self._text = text; self.prompt = prompt }
    var body: some View {
        LabeledContent(title) {
            TextField(title, text: $text, prompt: Text(prompt).foregroundStyle(Sy.t4))
                .labelsHidden().textFieldStyle(.plain).font(.sy(12.5)).foregroundStyle(Sy.t1)
                .focused($focused)
                .padding(.horizontal, 10).frame(height: 28)
                .background(RoundedRectangle(cornerRadius: Sy.rLinha, style: .continuous).fill(Sy.a1))
                .overlay(RoundedRectangle(cornerRadius: Sy.rLinha, style: .continuous).strokeBorder(focused ? Sy.t4 : Sy.l1, lineWidth: 1))
                .frame(maxWidth: 320)
        }
    }
}

/// Ponto vivo: pulsa só enquanto há trabalho.
struct SyPontoVivo: View {
    var color: Color = Sy.cobre
    var animating = true
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        ZStack {
            Circle().fill(color).opacity(animating && !reduce ? (pulse ? 0 : 0.4) : 0.28)
                .scaleEffect(animating && !reduce ? (pulse ? 3 : 1) : 1.8)
            Circle().fill(color)
        }
        .frame(width: 8, height: 8)
        .onAppear {
            guard animating && !reduce else { return }
            withAnimation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 3).repeatForever(autoreverses: false)) { pulse = true }
        }
    }
}
