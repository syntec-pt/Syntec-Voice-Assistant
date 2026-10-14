import Foundation
import SwiftData

@Model final class HistoryEntry {
    var date: Date
    var appName: String
    var bundleID: String
    var mode: String
    var rawText: String
    var finalText: String
    var transcriptionEngine: String
    var cleanupEngine: String
    var audioSeconds: Double
    var processingSeconds: Double
    // Campos com valor por omissão: a migração leve do SwiftData preenche-os nos registos antigos.
    var transcribeSeconds: Double = 0
    var costUSD: Double = 0
    /// Ficheiro em Audios/ (vazio se não foi guardado ou já foi apagado).
    var audioFile: String = ""

    init(date: Date = .now, appName: String, bundleID: String, mode: String, rawText: String, finalText: String,
         transcriptionEngine: String, cleanupEngine: String, audioSeconds: Double, processingSeconds: Double,
         transcribeSeconds: Double = 0, costUSD: Double = 0, audioFile: String = "") {
        self.date = date; self.appName = appName; self.bundleID = bundleID; self.mode = mode
        self.rawText = rawText; self.finalText = finalText
        self.transcriptionEngine = transcriptionEngine; self.cleanupEngine = cleanupEngine
        self.audioSeconds = audioSeconds; self.processingSeconds = processingSeconds
        self.transcribeSeconds = transcribeSeconds; self.costUSD = costUSD; self.audioFile = audioFile
    }
}

/// Termo com a grafia certa. `spokenAs` lista, separadas por vírgulas, as formas como a transcrição costuma sair.
@Model final class DictionaryEntry {
    var term: String
    var spokenAs: String
    var createdAt: Date
    init(term: String, spokenAs: String = "", createdAt: Date = .now) {
        self.term = term; self.spokenAs = spokenAs; self.createdAt = createdAt
    }
    var variants: [String] {
        spokenAs.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

/// Dizes o gatilho, cola o texto guardado.
@Model final class Snippet {
    var trigger: String
    var expansion: String
    var createdAt: Date
    init(trigger: String, expansion: String, createdAt: Date = .now) {
        self.trigger = trigger; self.expansion = expansion; self.createdAt = createdAt
    }
}

@MainActor
final class DataStore {
    static let shared = DataStore()
    let container: ModelContainer

    private init() {
        let dir = AppPaths.support
        let url = dir.appendingPathComponent("dados.store")
        let config = ModelConfiguration(url: url)
        do {
            container = try ModelContainer(for: HistoryEntry.self, DictionaryEntry.self, Snippet.self, Note.self, configurations: config)
        } catch {
            fatalError("Não foi possível abrir a base de dados: \(error)")
        }
    }

    var context: ModelContext { container.mainContext }

    func dictionary() -> [DictionaryEntry] { (try? context.fetch(FetchDescriptor<DictionaryEntry>())) ?? [] }
    func snippets() -> [Snippet] { (try? context.fetch(FetchDescriptor<Snippet>())) ?? [] }

    /// Importa termos de `importar-dicionario.txt` (na pasta da app), uma linha por termo:
    /// `Termo | variante, variante`. Junta às variantes existentes e renomeia o ficheiro para não repetir.
    func importDictionaryFile() {
        let url = AppPaths.support.appendingPathComponent("importar-dicionario.txt")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        var entries = dictionary()
        var added = 0, merged = 0
        for line in text.split(whereSeparator: \.isNewline) {
            let l = line.trimmingCharacters(in: .whitespaces)
            guard !l.isEmpty, !l.hasPrefix("#") else { continue }
            let parts = l.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            let term = parts[0]
            let variants = parts.count > 1 ? parts[1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } : []
            guard !term.isEmpty else { continue }
            if let e = entries.first(where: { $0.term.lowercased() == term.lowercased() }) {
                let new = variants.filter { v in !e.variants.contains { $0.lowercased() == v.lowercased() } }
                if !new.isEmpty { e.spokenAs = (e.variants + new).joined(separator: ", "); merged += 1 }
            } else {
                let e = DictionaryEntry(term: term, spokenAs: variants.joined(separator: ", "))
                context.insert(e); entries.append(e); added += 1
            }
        }
        try? context.save()
        try? FileManager.default.moveItem(at: url, to: url.deletingPathExtension().appendingPathExtension("importado-\(Int(Date().timeIntervalSince1970)).txt"))
        DiagLog.write("dicionário: importados \(added) termos novos, \(merged) com variantes novas")
    }

    /// Importa snippets de `importar-snippets.txt`: `gatilho | texto` por linha; `\n` no texto vira quebra de linha.
    /// Um gatilho que já existe fica com o texto novo.
    func importSnippetsFile() {
        let url = AppPaths.support.appendingPathComponent("importar-snippets.txt")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let existing = snippets()
        var n = 0
        for line in text.split(whereSeparator: \.isNewline) {
            let l = line.trimmingCharacters(in: .whitespaces)
            guard !l.isEmpty, !l.hasPrefix("#") else { continue }
            let parts = l.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { continue }
            let expansion = parts[1].replacingOccurrences(of: "\\n", with: "\n")
            if let s = existing.first(where: { $0.trigger.lowercased() == parts[0].lowercased() }) { s.expansion = expansion }
            else { context.insert(Snippet(trigger: parts[0], expansion: expansion)) }
            n += 1
        }
        try? context.save()
        try? FileManager.default.moveItem(at: url, to: url.deletingPathExtension().appendingPathExtension("importado-\(Int(Date().timeIntervalSince1970)).txt"))
        DiagLog.write("snippets: importados \(n)")
    }

    /// `importar-estilo.txt`: substitui as preferências de estilo (Definições > Contexto) pelo conteúdo do ficheiro.
    func importStyleFile() {
        let url = AppPaths.support.appendingPathComponent("importar-estilo.txt")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        Settings.shared.personalStyle = text.trimmingCharacters(in: .whitespacesAndNewlines)
        try? FileManager.default.moveItem(at: url, to: url.deletingPathExtension().appendingPathExtension("importado-\(Int(Date().timeIntervalSince1970)).txt"))
        DiagLog.write("estilo: preferências atualizadas (\(text.count) caracteres)")
    }

    func addHistory(_ e: HistoryEntry) {
        guard Settings.shared.keepHistory else { return }
        context.insert(e)
        try? context.save()
    }

    func pruneHistory() {
        let days = Settings.shared.historyRetentionDays
        guard days > 0 else { return }
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        let old = (try? context.fetch(FetchDescriptor<HistoryEntry>(predicate: #Predicate { $0.date < cutoff }))) ?? []
        old.forEach { context.delete($0) }
        try? context.save()
    }

    func clearHistory() {
        try? context.delete(model: HistoryEntry.self)
        try? context.save()
    }
}

enum AppPaths {
    static var support: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Syntec Voice Assistant", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    static var models: URL {
        let dir = support.appendingPathComponent("Modelos", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
