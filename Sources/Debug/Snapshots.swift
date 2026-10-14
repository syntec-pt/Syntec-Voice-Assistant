import AppKit
import SwiftUI
import SwiftData

/// --snapshots <pasta>: desenha a cápsula em cada estado para PNG (verificação visual).
@MainActor
enum Snapshots {
    static func render(to dir: URL) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Definições (renderização fora do ecrã: os controlos nativos não aparecem, a estrutura sim).
        for section in [SettingsSection.general, .engines, .dictionary] {
            SettingsNavigation.shared.section = section
            let v = SettingsView().modelContainer(DataStore.shared.container).environment(\.colorScheme, .dark)
            await save(v, size: NSSize(width: 980, height: 760), to: dir.appendingPathComponent("def-\(section.id).png"))
        }
        // Histórico com dados de prova em memória: 12 ditados hoje e 3 ontem (os de ontem não podem aparecer).
        if let mem = try? ModelContainer(for: HistoryEntry.self, DictionaryEntry.self, Snippet.self, Note.self,
                                         configurations: ModelConfiguration(isStoredInMemoryOnly: true)) {
            let start = Calendar.current.startOfDay(for: .now)
            for i in 0..<12 {
                mem.mainContext.insert(HistoryEntry(date: start.addingTimeInterval(Double(9 * 3600 + i * 600)), appName: "Notas", bundleID: "", mode: "pushToTalk",
                    rawText: "", finalText: "Ditado de prova número \(i + 1) de hoje.", transcriptionEngine: "openrouter", cleanupEngine: "openrouter", audioSeconds: 5, processingSeconds: 1.2))
            }
            for i in 0..<3 {
                mem.mainContext.insert(HistoryEntry(date: start.addingTimeInterval(-Double(3600 * (i + 1))), appName: "Mail", bundleID: "", mode: "pushToTalk",
                    rawText: "", finalText: "ONTEM \(i + 1) não devia aparecer.", transcriptionEngine: "openrouter", cleanupEngine: "openrouter", audioSeconds: 5, processingSeconds: 1.2))
            }
            try? mem.mainContext.save()
            SettingsNavigation.shared.section = .history
            let v = SettingsView().modelContainer(mem).environment(\.colorScheme, .dark)
            await save(v, size: NSSize(width: 980, height: 900), to: dir.appendingPathComponent("def-historico.png"))
        }
        let c = DictationController.shared
        let states: [(String, DictationController.Phase, Bool)] = [
            ("repouso", .idle, false), ("menu", .idle, true), ("a-ouvir", .recording(.pushToTalk), false),
            ("a-processar", .processing(.pushToTalk), false), ("colado", .done("Colado"), false),
            ("erro", .failed("Transcrição: falta a chave do OpenRouter."), false)]
        let savedPos = Settings.shared.barPosition
        defer { Settings.shared.barPosition = savedPos }
        for vertical in [false, true] {
        Settings.shared.barPosition = vertical ? .right : .bottom
        let sz = vertical ? NSSize(width: 520, height: 280) : NSSize(width: 520, height: 64)
        for (name, phase, hover) in states {
            c.setPhaseForSnapshot(phase)
            for i in 0..<22 { c.level = Float(abs(sin(Double(i) * 0.7))) * 0.8 }
            let v = FlowBar(previewHover: hover).environmentObject(c).environmentObject(OverlayController.shared.model).frame(width: sz.width, height: sz.height).background(Color(white: 0.45))
            await save(v, size: sz, to: dir.appendingPathComponent("barra-\(vertical ? "v" : "h")-\(name).png"))
        }
        }
    }

    private static func save<V: View>(_ view: V, size: NSSize, to url: URL) async {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -5000, y: -5000))
        window.orderFrontRegardless()
        try? await Task.sleep(nanoseconds: 600_000_000)
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        window.orderOut(nil)
    }
}
