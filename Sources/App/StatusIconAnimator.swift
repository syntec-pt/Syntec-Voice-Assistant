import AppKit
import Combine

/// Animação do ícone da barra de menus: reage à voz a ouvir, pisca a processar, normal no resto.
/// Um só temporizador de cada vez; qualquer mudança de estado cancela o anterior.
@MainActor
final class StatusIconAnimator {
    private var timer: Timer?
    private var subscription: AnyCancellable?
    private let level: () -> Float
    private(set) var mode = "normal"   // para testes: normal, voz, processar
    /// Para testes: força o valor de "Reduzir movimento" em vez de ler o do sistema.
    var reduceMotionOverride: Bool?

    static let silenceFloor: CGFloat = 0.5          // a ouvir em silêncio (não pode parecer "apagado")
    static let reducedRecording: CGFloat = 0.6      // Reduzir movimento: a ouvir
    static let reducedProcessing: CGFloat = 0.85    // Reduzir movimento: a processar (distinto)

    init(level: @escaping () -> Float) { self.level = level }

    /// Liga o ícone ao estado do ditado. Usado pela app e pelo teste: usa SEMPRE o valor emitido,
    /// porque o @Published avisa antes de mudar (ler controller.phase aqui dava o estado anterior).
    func bind(to phase: Published<DictationController.Phase>.Publisher, button: NSView) {
        subscription = phase.sink { [weak self, weak button] p in
            guard let self, let button else { return }
            self.update(button: button, phase: p)
        }
    }

    func update(button: NSView, phase: DictationController.Phase) {
        let newMode: String
        switch phase { case .recording: newMode = "voz"; case .processing: newMode = "processar"; default: newMode = "normal" }
        // Trocar de modo a meio (ex.: ditar para comando) volta a emitir "a ouvir": não reiniciar o brilho.
        if newMode == mode && timer != nil { return }
        mode = newMode
        timer?.invalidate(); timer = nil
        button.layer?.removeAllAnimations()
        let reduce = reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        switch newMode {
        case "voz":
            if reduce { button.alphaValue = Self.reducedRecording; return }
            var smooth = Self.silenceFloor
            button.alphaValue = smooth
            schedule { [weak self, weak button] in
                guard let self, let button else { return }
                let target = Self.silenceFloor + min(1, CGFloat(self.level()) * 1.6) * (1 - Self.silenceFloor)
                smooth += (target - smooth) * 0.35
                button.alphaValue = smooth
            }
        case "processar":
            if reduce { button.alphaValue = Self.reducedProcessing; return }
            let start = Date()
            schedule { [weak button] in
                let t = Date().timeIntervalSince(start)
                button?.alphaValue = 0.25 + 0.75 * CGFloat((sin(t * 2 * .pi / 0.9) + 1) / 2)
            }
        default:
            button.alphaValue = 1
        }
    }

    /// Temporizador nos modos "common" do run loop: continua a animar com o menu do ícone aberto.
    private func schedule(_ tick: @escaping @MainActor () -> Void) {
        let t = Timer(timeInterval: 0.05, repeats: true) { _ in MainActor.assumeIsolated { tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    var isAnimating: Bool { timer != nil }
}
