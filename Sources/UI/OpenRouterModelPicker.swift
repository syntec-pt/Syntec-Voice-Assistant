import SwiftUI

/// Lista de modelos do OpenRouter (endpoint público /api/v1/models, sem chave).
@MainActor
final class OpenRouterCatalog: ObservableObject {
    static let shared = OpenRouterCatalog()

    struct Model: Identifiable, Hashable {
        let id: String
        let name: String
        let acceptsAudio: Bool
        var isTranscriber = false
        let promptPrice: Double   // USD por milhão de tokens
        let completionPrice: Double
    }

    @Published private(set) var models: [Model] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?

    func isTranscriptionModel(_ id: String) async -> Bool {
        if models.isEmpty { await load() }
        if let m = models.first(where: { $0.id == id }) { return m.isTranscriber }
        return id.contains("whisper") || id.contains("transcribe") || id.contains("asr") || id.contains("stt")
    }

    func load(force: Bool = false) async {
        guard force || models.isEmpty, !loading else { return }
        loading = true; error = nil
        defer { loading = false }
        do {
            let (data, _) = try await URLSession.shared.data(from: URL(string: "https://openrouter.ai/api/v1/models")!)
            struct R: Decodable {
                struct M: Decodable {
                    struct A: Decodable { let input_modalities: [String]?; let output_modalities: [String]? }
                    struct P: Decodable { let prompt: String?; let completion: String? }
                    let id: String; let name: String?; let architecture: A?; let pricing: P?
                }
                let data: [M]
            }
            let r = try JSONDecoder().decode(R.self, from: data)
            let (sttData, _) = try await URLSession.shared.data(from: URL(string: "https://openrouter.ai/api/v1/models?output_modalities=transcription")!)
            let stt = (try? JSONDecoder().decode(R.self, from: sttData).data) ?? []
            let transcribers = stt.map { m in
                Model(id: m.id, name: m.name ?? m.id, acceptsAudio: true, isTranscriber: true,
                      promptPrice: (Double(m.pricing?.prompt ?? "0") ?? 0) * 1_000_000,
                      completionPrice: (Double(m.pricing?.completion ?? "0") ?? 0) * 1_000_000)
            }.sorted { $0.id < $1.id }
            models = transcribers + r.data
                .filter { ($0.architecture?.output_modalities ?? ["text"]).contains("text") && !$0.id.hasSuffix(":batch") }
                .map { m in
                    Model(id: m.id, name: m.name ?? m.id,
                          acceptsAudio: m.architecture?.input_modalities?.contains("audio") ?? false,
                          promptPrice: (Double(m.pricing?.prompt ?? "0") ?? 0) * 1_000_000,
                          completionPrice: (Double(m.pricing?.completion ?? "0") ?? 0) * 1_000_000)
                }
                .sorted { $0.id < $1.id }
        } catch {
            self.error = "Não consegui obter a lista de modelos: \(error.localizedDescription)"
        }
    }
}

struct OpenRouterModelPicker: View {
    let title: String
    @Binding var selection: String
    let audioOnly: Bool
    @ObservedObject private var catalog = OpenRouterCatalog.shared
    @State private var search = ""
    /// Fechado por defeito: a lista só abre para trocar de modelo, evitando mudanças por engano.
    @State private var expanded = false

    private var filtered: [OpenRouterCatalog.Model] {
        catalog.models.filter { m in
            (audioOnly ? m.acceptsAudio : !m.isTranscriber) &&
            (search.isEmpty || m.id.localizedCaseInsensitiveContains(search) || m.name.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.sy(13))
                Spacer()
                Text(selection).font(.sy(12, .medium))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Capsule().fill(Sy.a3)).overlay(Capsule().strokeBorder(Sy.l2))
                Button(expanded ? "Cancelar" : "Mudar…") {
                    withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
                    if !expanded { search = "" }
                }
            }
            if expanded {
            HStack {
                TextField("Procurar", text: $search, prompt: Text(audioOnly ? "Procurar modelos (ex.: whisper, scribe, gemini)" : "Procurar modelos (ex.: haiku, gpt, gemini)"))
                    .labelsHidden()
                    .textFieldStyle(.plain).font(.sy(12.5))
                    .padding(.horizontal, 10).frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: Sy.rLinha).fill(Sy.a1))
                    .overlay(RoundedRectangle(cornerRadius: Sy.rLinha).strokeBorder(Sy.l1))
                Button(catalog.loading ? "A carregar…" : "Atualizar") { Task { await catalog.load(force: true) } }
                    .disabled(catalog.loading)
            }
            if let e = catalog.error { Text(e).font(.sy(12)).foregroundStyle(Sy.cobre) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(filtered.prefix(150)) { m in
                        Button {
                            selection = m.id
                            search = ""
                            withAnimation(.easeOut(duration: 0.15)) { expanded = false }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(m.id).font(.sy(12.5, m.id == selection ? .semibold : .regular))
                                    Text(m.name).font(.sy(10.5)).foregroundStyle(Sy.t3)
                                }
                                Spacer()
                                if m.isTranscriber {
                                    Text("transcrição").font(.sy(10.5, .medium)).padding(.horizontal, 5).padding(.vertical, 2)
                                        .foregroundStyle(Sy.bom).background(Capsule().fill(Sy.bom.opacity(0.14)))
                                }
                                Text(price(m)).font(.sy(10.5)).monospacedDigit().foregroundStyle(Sy.t3)
                            }
                            .padding(.vertical, 5).padding(.horizontal, 8)
                            .background(RoundedRectangle(cornerRadius: Sy.rLinha).fill(m.id == selection ? Sy.a3 : Color.clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if filtered.isEmpty && !catalog.loading {
                        Text("Nenhum modelo encontrado.").font(.sy(12)).foregroundStyle(Sy.t3).padding(8)
                    }
                }
            }
            .frame(height: 170)
            .background(RoundedRectangle(cornerRadius: Sy.rLinha).fill(Sy.a1)).overlay(RoundedRectangle(cornerRadius: Sy.rLinha).strokeBorder(Sy.l1))
            Text(audioOnly ? "Os marcados \"transcrição\" são modelos dedicados (Whisper, Scribe...), com preço aproximado por minuto se o OpenRouter cobrar ao segundo. Os outros são modelos que ouvem áudio, com preço por milhão de tokens." : "Preço por milhão de tokens (entrada / saída), segundo o OpenRouter.").font(.sy(10.5)).foregroundStyle(Sy.t4)
            }
        }
        .task { await catalog.load() }
    }

    private func price(_ m: OpenRouterCatalog.Model) -> String {
        if m.promptPrice == 0 && m.completionPrice == 0 { return "grátis" }
        if m.isTranscriber && m.completionPrice == 0 {
            let perMin = m.promptPrice / 1_000_000 * 60
            return (perMin < 0.01 ? String(format: "$%.4f", perMin) : String(format: "$%.2f", perMin)) + " / min"
        }
        return String(format: "$%.2f / $%.2f", m.promptPrice, m.completionPrice)
    }
}

/// Fornecedores que servem um modelo no OpenRouter (GET /models/{id}/endpoints).
struct OpenRouterProviderPicker: View {
    let model: String
    @Binding var provider: String
    @State private var options: [(slug: String, name: String, price: String)] = []

    var body: some View {
        HStack {
            Text("Fornecedor").font(.sy(13))
            Spacer()
            Picker("Fornecedor", selection: $provider) {
                Text("Automático (o OpenRouter escolhe)").tag("")
                ForEach(options, id: \.slug) { o in Text("\(o.name)  \(o.price)").tag(o.slug) }
                if !provider.isEmpty && !options.contains(where: { $0.slug == provider }) { Text(provider).tag(provider) }
            }.labelsHidden().frame(maxWidth: 300)
        }
        .task(id: model) { await load() }
    }

    private func load() async {
        guard let url = URL(string: "https://openrouter.ai/api/v1/models/\(model)/endpoints"),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let eps = (obj["data"] as? [String: Any])?["endpoints"] as? [[String: Any]] else { options = []; return }
        options = eps.compactMap { e in
            guard let tag = e["tag"] as? String, let name = e["provider_name"] as? String else { return nil }
            let slug = tag.split(separator: "/").first.map(String.init) ?? tag
            let p = Double((e["pricing"] as? [String: Any])?["prompt"] as? String ?? "0") ?? 0
            return (slug, name, p > 0 ? String(format: "$%.4f/min", p * 60) : "")
        }
    }
}
