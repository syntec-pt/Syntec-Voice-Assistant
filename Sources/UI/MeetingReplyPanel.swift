import AppKit
import SwiftUI

@MainActor
final class MeetingReplyPanel {
    static let shared = MeetingReplyPanel()
    private var panel: NSPanel?
    private var expiry: Task<Void, Never>?

    func show(question: String, answer: String) {
        hide()
        let pill = OverlayController.shared.visiblePillFrame
        let pillScreen = pill.flatMap { rect in NSScreen.screens.first { $0.frame.contains(NSPoint(x: rect.midX, y: rect.midY)) } }
        guard let screen = pillScreen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let size = NSSize(width: min(420, screen.visibleFrame.width - 32), height: 280)
        let panel = ReplyPanel(contentRect: NSRect(origin: .zero, size: size),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.hidesOnDeactivate = false; panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.sharingType = .none
        panel.contentView = NSHostingView(rootView: MeetingReplyCard(question: question, answer: answer) { [weak self] in self?.hide() })
        let frame = screen.visibleFrame
        let desired = pill.map { NSPoint(x: $0.midX - size.width / 2, y: $0.maxY + 8) }
            ?? NSPoint(x: frame.maxX - size.width - 24, y: frame.minY + 80)
        panel.setFrameOrigin(NSPoint(x: min(max(frame.minX, desired.x), frame.maxX - size.width),
                                     y: min(max(frame.minY, desired.y), frame.maxY - size.height)))
        self.panel = panel
        panel.orderFrontRegardless()
        expiry = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 25_000_000_000) } catch { return }
            self?.hide()
        }
    }

    func hide() {
        expiry?.cancel(); expiry = nil
        panel?.orderOut(nil); panel = nil
    }
}

private final class ReplyPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct MeetingReplyCard: View {
    let question: String
    let answer: String
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("SUGESTÃO DE RESPOSTA").font(.sy(10.5, .medium)).tracking(1.2).foregroundStyle(Sy.teal)
                Spacer()
                Image(systemName: "xmark").font(.sy(12)).foregroundStyle(Sy.Night.t3)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(question).font(.sy(12.5)).foregroundStyle(Sy.Night.t3)
                    Text(answer).font(.sy(15)).foregroundStyle(Sy.Night.t1)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: Sy.rCartao).fill(Sy.Night.n1.opacity(0.96)))
        .overlay(RoundedRectangle(cornerRadius: Sy.rCartao).strokeBorder(Sy.Night.l2))
        .contentShape(RoundedRectangle(cornerRadius: Sy.rCartao))
        .onTapGesture(perform: dismiss)
        .accessibilityLabel("Sugestão de resposta. \(question) \(answer)")
        .accessibilityAction(named: "Fechar", dismiss)
        .padding(4)
    }
}
