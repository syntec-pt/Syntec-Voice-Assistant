import AppKit
import AVFoundation

/// Áudio dos ditados, só neste Mac, apagado ao fim de `Settings.audioRetentionHours` (24 h por omissão).
/// Serve para ouvir o que foi dito quando a transcrição sai mal ou falha, e para o descarregar.
@MainActor
enum AudioArchive {
    static var folder: URL {
        let dir = AppPaths.support.appendingPathComponent("Audios", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Grava o áudio e devolve o nome do ficheiro (vazio se estiver desligado ou falhar).
    static func save(_ samples: [Float], date: Date = .now) -> String {
        guard Settings.shared.keepAudio, !samples.isEmpty else { return "" }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let m4a = AudioUtils.m4aData(samples)
        let name = "ditado_\(f.string(from: date))." + (m4a != nil ? "m4a" : "wav")
        do { try (m4a ?? AudioUtils.wavData(samples)).write(to: folder.appendingPathComponent(name)) }
        catch { DiagLog.write("áudio: não consegui gravar (\(error.localizedDescription))"); return "" }
        return name
    }

    static func url(_ name: String) -> URL? {
        guard !name.isEmpty else { return nil }
        let u = folder.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    /// Apaga os áudios mais antigos do que o prazo.
    static func prune() {
        let hours = max(1, Settings.shared.audioRetentionHours)
        let cutoff = Date().addingTimeInterval(-Double(hours) * 3600)
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        var n = 0
        for u in files {
            let d = (try? u.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            if d < cutoff { try? fm.removeItem(at: u); n += 1 }
        }
        if n > 0 { DiagLog.write("áudio: apagados \(n) com mais de \(hours) h") }
    }

    // MARK: Ouvir e guardar

    private static var player: AVAudioPlayer?
    private(set) static var playing = ""

    static func togglePlay(_ name: String) {
        if playing == name { player?.stop(); player = nil; playing = ""; return }
        guard let u = url(name), let p = try? AVAudioPlayer(contentsOf: u) else { return }
        player?.stop()
        player = p; playing = name
        p.play()
    }

    /// Pergunta onde guardar uma cópia (como o "descarregar" do Wispr Flow).
    static func saveCopy(_ name: String) {
        guard let u = url(name) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let dest = panel.url {
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.copyItem(at: u, to: dest)
        }
    }
}
