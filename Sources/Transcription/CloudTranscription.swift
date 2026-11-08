import Foundation

/// OpenAI e Groq usam a mesma API (/audio/transcriptions, multipart).
struct OpenAICompatibleTranscription: TranscriptionEngine {
    let provider: TranscriptionProvider

    var name: String {
        provider == .groq ? "Groq \(Settings.shared.groqTranscribeModel)" : "OpenAI \(Settings.shared.openAITranscribeModel)"
    }

    func transcribe(samples: [Float], language: DictationLanguage, vocabulary: [String]) async throws -> String {
        let (url, key, model): (String, APIKey, String) = provider == .groq
            ? ("https://api.groq.com/openai/v1/audio/transcriptions", .groq, Settings.shared.groqTranscribeModel)
            : ("https://api.openai.com/v1/audio/transcriptions", .openai, Settings.shared.openAITranscribeModel)
        guard let apiKey = Keychain.get(key) else { throw EngineError("Falta a chave de API \(key.label).") }

        let boundary = "syntec-\(UUID().uuidString)"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
        }
        field("model", model)
        field("response_format", "json")
        if let code = language.whisperCode { field("language", code) }
        if !vocabulary.isEmpty { field("prompt", vocabulary.prefix(60).joined(separator: ", ")) }
        let audio = AudioUtils.m4aData(samples)
        let (fname, ctype) = audio != nil ? ("audio.m4a", "audio/mp4") : ("audio.wav", "audio/wav")
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(fname)\"\r\nContent-Type: \(ctype)\r\n\r\n".data(using: .utf8)!)
        body.append(audio ?? AudioUtils.wavData(samples))
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var req = URLRequest(url: URL(string: url)!)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw EngineError("\(provider == .groq ? "Groq" : "OpenAI") devolveu \(status): \(String(data: data, encoding: .utf8)?.prefix(200) ?? "")")
        }
        struct R: Decodable { let text: String }
        return try JSONDecoder().decode(R.self, from: data).text
    }
}

/// Transcrição pelo OpenRouter.
/// Modelos de transcrição dedicados (Whisper, Scribe, Voxtral...) usam /audio/transcriptions;
/// modelos multimodais (Gemini...) recebem o áudio por /chat/completions.
struct OpenRouterTranscription: TranscriptionEngine {
    var modelOverride: String? = nil
    var providerOverride: String? = nil
    var name: String {
        let p = providerOverride ?? Settings.shared.openRouterTranscribeProvider
        return "OpenRouter \(modelOverride ?? Settings.shared.openRouterTranscribeModel)" + (p.isEmpty ? "" : " via \(p)")
    }

    func transcribe(samples: [Float], language: DictationLanguage, vocabulary: [String]) async throws -> String {
        let model = modelOverride ?? Settings.shared.openRouterTranscribeModel
        let t0 = Date()
        let isDedicated = modelOverride != nil ? true : await OpenRouterCatalog.shared.isTranscriptionModel(model)
        DiagLog.write(String(format: "tempo: catálogo %.2fs", Date().timeIntervalSince(t0)))
        guard isDedicated else { return try await viaChat(model, samples, language, vocabulary) }
        // Vocabulário do dicionário (keyterms): só alguns modelos aceitam; os outros devolvem 400.
        let noKeyterms = Set(UserDefaults.standard.stringArray(forKey: "modelsWithoutKeyterms") ?? [])
        let terms = Array(vocabulary.filter { !$0.isEmpty && $0.count <= 100 }.prefix(100))
        if !terms.isEmpty && !noKeyterms.contains(model) {
            do { return try await dedicated(model, samples, language, keyterms: terms) }
            // Só um 400 que fala do vocabulário desliga o vocabulário; um 400 por outra razão (áudio, fornecedor) não.
            catch let e as EngineError where e.message.contains("400") && e.message.lowercased().contains("keyterm") {
                UserDefaults.standard.set(Array(noKeyterms.union([model])), forKey: "modelsWithoutKeyterms")
                DiagLog.write("transcrição: \(model) não aceita vocabulário, a repetir sem ele")
            }
        }
        return try await dedicated(model, samples, language, keyterms: [])
    }

    private func dedicated(_ model: String, _ samples: [Float], _ language: DictationLanguage, keyterms: [String]) async throws -> String {
        guard let key = Keychain.get(.openrouter) else { throw EngineError("Falta a chave do OpenRouter.") }
        let boundary = "syntec-\(UUID().uuidString)"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
        }
        field("model", model)
        if let code = language.whisperCode { field("language", code) }
        for t in keyterms { field("keyterms[]", t) }
        let provider = (providerOverride ?? Settings.shared.openRouterTranscribeProvider).trimmingCharacters(in: .whitespaces)
        if !provider.isEmpty {
            // Só este fornecedor, sem passar para outro se falhar.
            let pref: [String: Any] = ["only": [provider], "order": [provider], "allow_fallbacks": false]
            if let json = try? JSONSerialization.data(withJSONObject: pref), let str = String(data: json, encoding: .utf8) { field("provider", str) }
        }
        let audio = AudioUtils.m4aData(samples)
        let (fname, ctype) = audio != nil ? ("audio.m4a", "audio/mp4") : ("audio.wav", "audio/wav")
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(fname)\"\r\nContent-Type: \(ctype)\r\n\r\n".data(using: .utf8)!)
        body.append(audio ?? AudioUtils.wavData(samples))
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        var req = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/audio/transcriptions")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("Syntec Voice Assistant", forHTTPHeaderField: "X-Title")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        let t1 = Date()
        let (data, resp) = try await URLSession.shared.data(for: req)
        DiagLog.write(String(format: "tempo: pedido de transcrição %.2fs (%d KB enviados)", Date().timeIntervalSince(t1), body.count / 1024))
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw EngineError("OpenRouter devolveu \(status): \(String(data: data, encoding: .utf8)?.prefix(300) ?? "")")
        }
        CostMeter.shared.add(json: data)
        struct R: Decodable { let text: String }
        return try JSONDecoder().decode(R.self, from: data).text
    }

    private func viaChat(_ model: String, _ samples: [Float], _ language: DictationLanguage, _ vocabulary: [String]) async throws -> String {
        var instr = "Transcreve este áudio palavra por palavra, exatamente como foi dito, com pontuação. Devolve só a transcrição, sem comentários. Se não houver fala, devolve vazio."
        if language == .ptPT { instr += " A fala é em português de Portugal: usa a grafia europeia." }
        if !vocabulary.isEmpty { instr += " Termos que podem aparecer: \(vocabulary.prefix(60).joined(separator: ", "))." }
        let p = Settings.shared.openRouterTranscribeProvider.trimmingCharacters(in: .whitespaces)
        let content: [[String: Any]] = [
            ["type": "text", "text": instr],
            ["type": "input_audio", "input_audio": ["data": AudioUtils.wavData(samples).base64EncodedString(), "format": "wav"]],
        ]
        return try await OpenRouter.chat(model: model, messages: [["role": "user", "content": content]], provider: p.isEmpty ? nil : p)
    }
}
