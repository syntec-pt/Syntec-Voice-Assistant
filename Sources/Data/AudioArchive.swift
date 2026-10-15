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

    /// Nome do ficheiro para este ditado (vazio se a gravação estiver desligada). Não grava nada.
    static func reserveName(date: Date = .now) -> String {
        guard Settings.shared.keepAudio else { return "" }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return "ditado_\(f.string(from: date)).m4a"
    }

    /// Grava o áudio fora do processo principal: converter para m4a pode demorar e nunca pode atrasar o colar.
    static func writeInBackground(_ samples: [Float], name: String) {
        guard !name.isEmpty, !samples.isEmpty else { return }
        let url = folder.appendingPathComponent(name)
        Task.detached(priority: .utility) {
            let data = AudioUtils.m4aData(samples) ?? AudioUtils.wavData(samples)
            do { try data.write(to: url) }
            catch { await MainActor.run { DiagLog.write("áudio: não consegui gravar (\(error.localizedDescription))") } }
        }
    }

    /// O conversor de AAC do macOS demora vários segundos a arrancar da primeira vez: aquece-o ao abrir a app.
    static func prewarmEncoder() {
        Task.detached(priority: .utility) {
            let t = Date()
            _ = AudioUtils.m4aData([Float](repeating: 0, count: Int(AudioRecorder.sampleRate / 4)))
            let s = Date().timeIntervalSince(t)
            await MainActor.run { DiagLog.write(String(format: "áudio: conversor m4a pronto em %.1fs", s)) }
        }
    }

    static func url(_ name: String) -> URL? {
        guard !name.isEmpty else { return nil }
        let u = folder.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    /// Apaga os áudios mais antigos do que o prazo.
    static func prune(folder targetFolder: URL? = nil, store: MeetingStore? = nil, now: Date = .now) {
        let hours = max(1, Settings.shared.audioRetentionHours)
        let cutoff = now.addingTimeInterval(-Double(hours) * 3600)
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: targetFolder ?? folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        // Se a loja não puder ser lida, nenhum áudio de reunião é elegível.
        let segments = try? (store ?? .shared).allSegments()
        var n = 0
        for u in files {
            if u.lastPathComponent.hasPrefix("reuniao_"), u.pathExtension == "wav" {
                guard let segments else { continue }
                let indexed = segments.filter { $0.audioFile == u.lastPathComponent }
                guard !indexed.isEmpty, indexed.allSatisfy({ $0.status == "done" }) else { continue }
            }
            let d = (try? u.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            if d < cutoff {
                do { try fm.removeItem(at: u); n += 1 }
                catch { DiagLog.write("áudio: falhou a limpeza de \(u.lastPathComponent)") }
            }
        }
        if n > 0 { DiagLog.write("áudio: apagados \(n) com mais de \(hours) h") }
    }

    // MARK: Ouvir e guardar

    private static var player: AVAudioPlayer?
    private(set) static var playing = ""

    /// Áudio a tocar neste momento (vazio quando acabou).
    static var nowPlaying: String { player?.isPlaying == true ? playing : "" }

    static func togglePlay(_ name: String) {
        if nowPlaying == name { player?.stop(); player = nil; playing = ""; return }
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
