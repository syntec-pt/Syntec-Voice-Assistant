import AppKit
import SwiftUI

/// Barra de ditado no fundo do ecrã.
/// Pequena e discreta em repouso; ao passar o rato mostra opções; ao ditar cresce e anima.
/// O painel nunca rouba o foco à app onde estás a escrever.
@MainActor
final class OverlayController {
    static let shared = OverlayController()
    private var panel: NSPanel?
    private var size: NSSize {
        Settings.shared.barPosition.isVertical ? NSSize(width: 520, height: 280) : NSSize(width: 520, height: 120)
    }

    /// Retângulo da cápsula em coordenadas do ecrã, incluindo a posição real do painel.
    var visiblePillFrame: NSRect? {
        guard let panel, panel.isVisible else { return nil }
        let f = panel.frame, size = model.pillSize
        switch Settings.shared.barPosition {
        case .bottom: return NSRect(x: f.midX - size.width / 2, y: f.minY + 4, width: size.width, height: size.height)
        case .top: return NSRect(x: f.midX - size.width / 2, y: f.maxY - size.height - 4, width: size.width, height: size.height)
        case .left: return NSRect(x: f.minX + 4, y: f.midY - size.height / 2, width: size.width, height: size.height)
        case .right: return NSRect(x: f.maxX - size.width - 4, y: f.midY - size.height / 2, width: size.width, height: size.height)
        }
    }

    /// Estado partilhado com a vista: rato por cima e tamanho atual da cápsula.
    final class Model: ObservableObject {
        @Published var hovering = false
        var pillSize = CGSize(width: 46, height: 10)
    }
    let model = Model()
    private var mouseTimer: Timer?
    private var leaveTask: DispatchWorkItem?

    func show() {
        if panel == nil { build() }
        position()
        panel?.orderFrontRegardless()
    }

    /// Com a barra sempre visível, "esconder" é só voltar ao tamanho pequeno (a vista trata disso).
    func hide() {
        if !Settings.shared.alwaysShowBar { panel?.orderOut(nil) }
    }

    func applyVisibilitySetting() {
        if Settings.shared.alwaysShowBar { show() }
        else if case .idle = DictationController.shared.phase { panel?.orderOut(nil) }
    }

    private func build() {
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .statusBar
        p.becomesKeyOnlyIfNeeded = true
        p.hidesOnDeactivate = false
        // As zonas transparentes deixam passar os cliques para as apps por baixo.
        // Só aceita o rato quando ele está em cima da cápsula (ver trackMouse); fora disso, os cliques passam.
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: FlowBar().environmentObject(DictationController.shared).environmentObject(model))
        host.frame = NSRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        p.contentView = host
        panel = p
        mouseTimer = Timer.scheduledTimer(withTimeInterval: 0.06, repeats: true) { _ in
            MainActor.assumeIsolated { OverlayController.shared.trackMouse() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { OverlayController.shared.position() }
        }
    }

    /// Zona sensível: a cápsula, com margem generosa quando está pequena.
    private func trackMouse() {
        guard let panel, panel.isVisible else { return }
        let f = panel.frame
        let vertical = Settings.shared.barPosition.isVertical
        let w = vertical ? max(model.pillSize.width, 26) + 8 : max(model.pillSize.width, 140)
        let h = vertical ? max(model.pillSize.height, 140) : max(model.pillSize.height, 26) + 8
        let zone: NSRect
        switch Settings.shared.barPosition {
        case .bottom: zone = NSRect(x: f.midX - w / 2, y: f.minY, width: w, height: h)
        case .top: zone = NSRect(x: f.midX - w / 2, y: f.maxY - h, width: w, height: h)
        case .left: zone = NSRect(x: f.minX, y: f.midY - h / 2, width: w + 4, height: h)
        case .right: zone = NSRect(x: f.maxX - w - 4, y: f.midY - h / 2, width: w + 4, height: h)
        }
        let inside = zone.contains(NSEvent.mouseLocation)
        panel.ignoresMouseEvents = !inside
        if inside {
            leaveTask?.cancel(); leaveTask = nil
            if !model.hovering { model.hovering = true }
        } else if model.hovering && leaveTask == nil {
            // Pequena tolerância para não fechar ao passar de raspão.
            let task = DispatchWorkItem { [weak self] in self?.model.hovering = false; self?.leaveTask = nil }
            leaveTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: task)
        }
    }

    func position() {
        guard let panel, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let f = screen.visibleFrame
        panel.setContentSize(size)
        let o: NSPoint
        switch Settings.shared.barPosition {
        case .bottom: o = NSPoint(x: f.midX - size.width / 2, y: f.minY + 6)
        case .top: o = NSPoint(x: f.midX - size.width / 2, y: f.maxY - size.height - 6)
        case .left: o = NSPoint(x: f.minX + 8, y: f.midY - size.height / 2)
        case .right: o = NSPoint(x: f.maxX - size.width - 8, y: f.midY - size.height / 2)
        }
        panel.setFrameOrigin(o)
    }
}

// MARK: Vista

struct FlowBar: View {
    @EnvironmentObject var controller: DictationController
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var meeting = MeetingController.shared
    @EnvironmentObject var bar: OverlayController.Model
    @State private var previewHover: Bool
    @State private var levels: [CGFloat] = Array(repeating: 0.05, count: 22)

    init(previewHover: Bool = false) { _previewHover = State(initialValue: previewHover) }
    private var hovering: Bool { bar.hovering || previewHover }

    private enum Look: Equatable { case idle, menu, recording, processing, message, reply }

    private var look: Look {
        switch controller.phase {
        case .recording: return .recording
        case .processing: return .processing
        case .done, .failed: return .message
        case .idle: return meeting.replyThinking ? .reply : hovering ? .menu : .idle
        }
    }

    private var vertical: Bool { settings.barPosition.isVertical }

    /// Cápsula em todos os estados, exceto o menu vertical (seria um círculo): aí cantos de 18.
    private var cornerRadius: CGFloat {
        (vertical && look == .menu) || showsLiveText ? 18 : min(pillSize.width, pillSize.height) / 2
    }

    private var pillSize: CGSize {
        if look == .reply { return CGSize(width: 240, height: 38) }
        if vertical {
            switch look {
            case .reply: return CGSize(width: 240, height: 38)
            case .idle: return CGSize(width: 10, height: 46)
            case .menu: return CGSize(width: 124, height: controller.lastResult.isEmpty ? 112 : 142)
            case .recording: return CGSize(width: 38, height: 150)
            case .processing: return CGSize(width: 38, height: 84)
            case .message: return isFailure ? CGSize(width: messageWidth, height: 38) : CGSize(width: 38, height: 52)
            }
        }
        switch look {
        case .reply: return CGSize(width: 240, height: 38)
        case .idle: return CGSize(width: 46, height: 10)
        case .menu: return CGSize(width: controller.lastResult.isEmpty ? 280 : 380, height: 38)
        case .recording: return showsLiveText ? CGSize(width: 460, height: 104) : CGSize(width: 232, height: 38)
        case .processing: return CGSize(width: 150, height: 38)
        case .message: return CGSize(width: messageWidth, height: 38)
        }
    }

    private var messageWidth: CGFloat {
        if case .failed(let m) = controller.phase { return min(500, CGFloat(m.count) * 6.6 + 60) + (controller.canRetry ? 130 : 0) }
        if case .done(let m) = controller.phase, m.count > 14 { return min(420, CGFloat(m.count) * 6.6 + 60) }
        return 130
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Com "Reduzir movimento" ligado: sem molas nem escalas, só transições curtas.
    private var spring: Animation { reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.38, dampingFraction: 0.78) }

    private var alignment: Alignment {
        switch settings.barPosition { case .bottom: return .bottom; case .top: return .top; case .left: return .leading; case .right: return .trailing }
    }

    var body: some View {
        VStack {
            ZStack {
                // Painel do Syntec HQ: n1 com fio l2 (noite), verniz a2 por cima.
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Sy.Night.n1.opacity(look == .idle ? 0.8 : 0.96))
                    .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(Sy.Night.a2))
                    .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(look == .idle ? Sy.Night.l2 : Sy.Night.l2, lineWidth: 1))
                    .shadow(color: .black.opacity(look == .idle ? 0 : 0.4), radius: 12, y: 4)
                content
                    .transition(reduceMotion ? .opacity :
                                .asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.85)).animation(spring.delay(0.08)),
                                            removal: .opacity.animation(.easeOut(duration: 0.1))))
                    .id(look)
            }
            .frame(width: pillSize.width, height: pillSize.height)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onTapGesture { tapPill() }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(accessibilityText)
            .padding(4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
        .animation(spring, value: look)
        .animation(spring, value: pillSize)
        .onAppear { bar.pillSize = pillSize }
        .onChange(of: pillSize) { _, new in bar.pillSize = new }
        .onReceive(controller.$level) { l in
            levels.removeFirst()
            levels.append(max(0.06, CGFloat(l)))
        }
    }

    @ViewBuilder private var content: some View {
        switch look {
        case .reply:
            HStack(spacing: 9) {
                PulsingDots()
                Text("A pensar numa resposta…").font(.sy(12.5, .medium)).foregroundStyle(Sy.Night.t2)
            }
        case .idle:
            EmptyView()
        case .menu:
            let buttons = Group {
                BarButton("Ditar") { controller.begin(mode: .handsFree) }
                BarButton(meeting.state == .recording || meeting.state == .paused || meeting.state == .resuming ? "Terminar" : "Reunião") {
                    let m = MeetingController.shared
                    let live = m.state == .recording || m.state == .paused || m.state == .resuming
                    SettingsNavigation.shared.section = .meetings
                    (NSApp.delegate as? AppDelegate)?.openSettings()
                    Task { if live { await m.finish() } else { await m.start() } }
                }
                if !controller.lastResult.isEmpty { BarButton("Colar último") { TextInserter.paste(controller.lastResult) } }
                BarButton("Definições") { (NSApp.delegate as? AppDelegate)?.openSettings() }
            }
            if vertical { VStack(spacing: 2) { buttons }.padding(.vertical, 8) }
            else { HStack(spacing: 4) { buttons }.padding(.horizontal, 8) }
        case .recording where vertical:
            Waveform(levels: levels).rotationEffect(.degrees(90)).frame(width: 24, height: 124)
        case .processing where vertical:
            PulsingDots(vertical: true)
        case .message where vertical && !isFailure:
            VStack(spacing: 4) {
                Circle().fill(Sy.Night.bom).frame(width: 7, height: 7)
                Text("OK").font(.sy(10.5, .semibold)).foregroundStyle(Sy.Night.t1)
            }
        case .recording:
            VStack(alignment: .leading, spacing: 8) {
                if showsLiveText {
                    // Altura fixa de 3 linhas, presa ao fim enquanto se fala; com o rato por cima dá para subir e ler o resto.
                    ScrollView(.vertical) {
                        Text(controller.liveText).font(.sy(12.5)).foregroundStyle(Sy.Night.t1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollIndicators(.automatic)
                    .defaultScrollAnchor(.bottom, for: .sizeChanges)
                    .frame(height: 50)
                }
                HStack(spacing: 10) {
                    SyPontoVivo(color: Sy.cobre)
                    Waveform(levels: levels)
                    Text(recordingLabel).font(.sy(12.5, .medium)).foregroundStyle(Sy.Night.t2)
                }
            }
            .padding(.horizontal, showsLiveText ? 16 : 0)
        case .processing:
            HStack(spacing: 9) {
                PulsingDots()
                Text("A processar").font(.sy(12.5, .medium)).foregroundStyle(Sy.Night.t2)
            }
        case .message:
            HStack(spacing: 8) {
                Circle().fill(isFailure ? Sy.Night.mau : Sy.Night.bom).frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text(messageText).font(.sy(12.5, .medium)).foregroundStyle(Sy.Night.t1).lineLimit(1)
                if isFailure && controller.canRetry {
                    BarButton("Tentar outra vez") { controller.retryLast() }
                }
            }
            .padding(.horizontal, 14)
        }
    }

    private var accessibilityText: String {
        if look == .reply { return "A pensar numa resposta…" }
        switch controller.phase {
        case .idle: return "Barra de ditado"
        case .recording: return "\(recordingLabel). Clica para terminar."
        case .processing: return "A processar o ditado"
        case .done(let m): return m
        case .failed(let m): return "Erro: \(m)"
        }
    }

    private var recordingLabel: String {
        if case .recording(let m) = controller.phase {
            switch m { case .pushToTalk: return "A ouvir"; case .handsFree: return "Mãos livres"; case .command: return "Comando" }
        }
        return ""
    }
    private var showsLiveText: Bool { look == .recording && !vertical && !controller.liveText.isEmpty }
    private var isFailure: Bool { if case .failed = controller.phase { return true }; return false }
    private var messageText: String {
        switch controller.phase { case .done(let m): return m; case .failed(let m): return m; default: return "" }
    }

    /// Clicar na barra durante o ditado termina-o.
    private func tapPill() {
        if case .recording = controller.phase { controller.finish() }
    }
}

private struct BarButton: View {
    let title: String
    let action: () -> Void
    @State private var hover = false
    init(_ title: String, action: @escaping () -> Void) { self.title = title; self.action = action }
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.sy(12.5, .medium))
                .foregroundStyle(hover ? Sy.Night.t1 : Sy.Night.t2)
                .padding(.horizontal, 10)
                .frame(minHeight: 28) // alvo de clique mínimo recomendado no macOS
                .background(Capsule().fill(hover ? Sy.Night.a3 : Color.clear))
                .overlay(Capsule().strokeBorder(hover ? Sy.Night.t4 : Color.clear, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .background(HoverTracker { inside in withAnimation(.easeOut(duration: 0.12)) { hover = inside } })
    }
}

/// Deteção de rato por cima que funciona mesmo com a app em segundo plano (o onHover do SwiftUI não).
struct HoverTracker: NSViewRepresentable {
    let onChange: (Bool) -> Void
    func makeNSView(context: Context) -> TrackingView { let v = TrackingView(); v.onChange = onChange; return v }
    func updateNSView(_ v: TrackingView, context: Context) { v.onChange = onChange }

    final class TrackingView: NSView {
        var onChange: ((Bool) -> Void)?
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }
        override func mouseEntered(with event: NSEvent) { onChange?(true) }
        override func mouseExited(with event: NSEvent) { onChange?(false) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil } // não bloqueia os cliques nos botões
    }
}

struct Waveform: View {
    let levels: [CGFloat]
    var body: some View {
        HStack(alignment: .center, spacing: 2.5) {
            ForEach(levels.indices, id: \.self) { i in
                Capsule().fill(Sy.Night.t1)
                    .frame(width: 2.5, height: 3 + levels[i] * 20)
            }
        }
        .frame(height: 24)
        .animation(.interpolatingSpring(stiffness: 260, damping: 18), value: levels)
    }
}

struct PulsingDots: View {
    var vertical = false
    @State private var on = false
    var body: some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 5))
        layout {
            ForEach(0..<3) { i in
                Circle().fill(Sy.Night.t2).frame(width: 5, height: 5)
                    .scaleEffect(on ? 1 : 0.6)
                    .opacity(on ? 1 : 0.3)
                    .animation(.easeInOut(duration: 0.45).repeatForever().delay(Double(i) * 0.15), value: on)
            }
        }
        .onAppear { on = true }
    }
}

/// Sugestão da própria app, junto da barra. Não inicia uma reunião sem uma ação da pessoa.
@MainActor
final class MeetingSuggestionPanel {
    static let shared = MeetingSuggestionPanel()
    private var panel: NSPanel?
    func show() {
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 390, height: 150),
                styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
            p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
            p.level = .statusBar; p.hidesOnDeactivate = false; p.becomesKeyOnlyIfNeeded = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.contentView = NSHostingView(rootView: MeetingSuggestionView())
            panel = p
        }
        guard let panel, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let f = screen.visibleFrame, size = panel.frame.size
        let origin: NSPoint
        switch Settings.shared.barPosition {
        case .bottom: origin = NSPoint(x: f.midX - size.width / 2, y: f.minY + 76)
        case .top: origin = NSPoint(x: f.midX - size.width / 2, y: f.maxY - size.height - 76)
        case .left: origin = NSPoint(x: f.minX + 54, y: f.midY - size.height / 2)
        case .right: origin = NSPoint(x: f.maxX - size.width - 54, y: f.midY - size.height / 2)
        }
        panel.setFrameOrigin(origin); panel.orderFrontRegardless()
    }
    func hide() { panel?.orderOut(nil) }
}

private struct MeetingSuggestionView: View {
    @ObservedObject private var detector = MeetingDetector.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let prompt = detector.prompt {
                Text(prompt.title).font(.sy(15, .medium)).foregroundStyle(Sy.Night.t1)
                HStack {
                    Button(prompt.isStart ? "Transcrever" : "Terminar") { detector.accept() }
                        .buttonStyle(SyFilledStyle())
                    Button(prompt.isStart ? "Agora não" : "Continuar") { detector.dismiss() }
                        .buttonStyle(SyCapStyle())
                }
            }
        }
        .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Sy.rCartao).fill(Sy.Night.n1))
        .overlay(RoundedRectangle(cornerRadius: Sy.rCartao).strokeBorder(Sy.Night.l2))
        .environment(\.colorScheme, .dark)
    }
}

private extension MeetingDetection.Prompt {
    var isStart: Bool { if case .start = self { return true }; return false }
}
