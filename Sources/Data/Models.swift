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

    init(date: Date = .now, appName: String, bundleID: String, mode: String, rawText: String, finalText: String,
         transcriptionEngine: String, cleanupEngine: String, audioSeconds: Double, processingSeconds: Double) {
        self.date = date; self.appName = appName; self.bundleID = bundleID; self.mode = mode
        self.rawText = rawText; self.finalText = finalText
        self.transcriptionEngine = transcriptionEngine; self.cleanupEngine = cleanupEngine
        self.audioSeconds = audioSeconds; self.processingSeconds = processingSeconds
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
