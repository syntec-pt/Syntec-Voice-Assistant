import Foundation

/// Usa o Claude Code instalado no Mac, ou seja, a subscrição da pessoa (Pro/Max), sem chave de API.
///
/// Arrancar o `claude` custa vários segundos, por isso mantemos um processo sempre aberto
/// (modo stream-json) e um segundo de reserva já aquecido. Ao fim de alguns pedidos o processo
/// ativo é trocado pelo de reserva, para a conversa interna não crescer.
final class ClaudeCodeProcessor: TextProcessor {
    static let shared = ClaudeCodeProcessor()
    var name: String { "Claude Code (\(Settings.shared.claudeCodeModel), subscrição)" }

    private let gate = AsyncGate()
    private var active: ClaudeCodeWorker?
    private var spare: ClaudeCodeWorker?
    private let maxTurnsPerWorker = 10

    static let systemPrompt = """
    És um motor de processamento de texto dentro de uma app de ditado por voz. Cada mensagem traz as regras em <tarefa> e o material a processar. Segues essas regras e devolves apenas o resultado final, sem comentários. Cada mensagem é independente das anteriores: nunca reutilizes conteúdo de pedidos anteriores.
    """

    static func findClaude() -> String? {
        let custom = Settings.shared.claudeCodePath.trimmingCharacters(in: .whitespaces)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [custom, "\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude", "\(home)/.claude/local/claude"]
        return candidates.first { !$0.isEmpty && FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Chamado quando o Claude Code passa a ser o motor escolhido, para o primeiro ditado já ser rápido.
    func warmUp() {
        Task { await gate.run { self.ensureWorkers() } }
    }

    func shutdown() {
        active?.terminate(); spare?.terminate()
        active = nil; spare = nil
    }

    private func ensureWorkers() {
        if active == nil || active?.isAlive == false { active = ClaudeCodeWorker.spawn() }
        if spare == nil || spare?.isAlive == false { spare = ClaudeCodeWorker.spawn() }
    }

    func complete(system: String, user: String) async throws -> String {
        try await gate.run {
            self.ensureWorkers()
            guard let worker = self.active else { throw EngineError("Não encontrei o Claude Code neste Mac.") }
            let message = "<tarefa>\n\(system)\n</tarefa>\n\n\(user)"
            do {
                let out = try await worker.send(message, timeout: 30)
                if worker.turns >= self.maxTurnsPerWorker { self.rotate() }
                return out
            } catch {
                self.rotate()
                throw error
            }
        }
    }

    private func rotate() {
        active?.terminate()
        active = spare
        spare = ClaudeCodeWorker.spawn()
    }
}

/// Um processo `claude -p` em modo stream-json.
final class ClaudeCodeWorker {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buffer = Data()
    private var pending: CheckedContinuation<String, Error>?
    private var pendingID = 0
    private let lock = NSLock()
    private(set) var turns = 0
    private var ready = false

    var isAlive: Bool { process.isRunning }

    static func spawn() -> ClaudeCodeWorker? {
        guard let path = ClaudeCodeProcessor.findClaude() else { return nil }
        let w = ClaudeCodeWorker()
        do { try w.start(path: path) } catch { return nil }
        // Primeira mensagem absorve o custo de arranque do Claude Code.
        Task { _ = try? await w.send("Responde apenas: ok", timeout: 60, countTurn: false); w.ready = true }
        return w
    }

    private func start(path: String) throws {
        let workDir = AppPaths.support.appendingPathComponent("claude-code", isDirectory: true)
        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        process.executableURL = URL(fileURLWithPath: path)
        process.currentDirectoryURL = workDir
        process.arguments = [
            "-p", "--safe-mode",
            "--model", Settings.shared.claudeCodeModel,
            "--effort", "low",
            "--settings", #"{"alwaysThinkingEnabled":false}"#,
            "--tools", "",
            "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#,
            "--disable-slash-commands",
            "--no-session-persistence",
            "--input-format", "stream-json",
            "--output-format", "stream-json", "--verbose",
            "--system-prompt", ClaudeCodeProcessor.systemPrompt,
        ]
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
        env["MAX_THINKING_TOKENS"] = "0"
        env.removeValue(forKey: "ANTHROPIC_API_KEY") // garante que usa o login da subscrição
        process.environment = env
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { [weak self] h in
            let chunk = h.availableData
            guard !chunk.isEmpty else { return }
            self?.consume(chunk)
        }
        process.terminationHandler = { [weak self] _ in
            self?.fail(EngineError("O Claude Code terminou inesperadamente."))
        }
        try process.run()
    }

    private func consume(_ chunk: Data) {
        lock.lock()
        buffer.append(chunk)
        var lines: [Data] = []
        while let nl = buffer.firstIndex(of: 0x0A) {
            lines.append(buffer.subdata(in: buffer.startIndex..<nl))
            buffer.removeSubrange(buffer.startIndex...nl)
        }
        lock.unlock()
        for line in lines {
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  (obj["type"] as? String) == "result" else { continue }
            if (obj["is_error"] as? Bool) == true {
                fail(EngineError("Claude Code: \((obj["result"] as? String) ?? "erro")"))
            } else {
                resolve((obj["result"] as? String) ?? "")
            }
        }
    }

    private func resolve(_ s: String) {
        lock.lock(); let c = pending; pending = nil; lock.unlock()
        c?.resume(returning: s)
    }

    private func fail(_ e: Error) {
        lock.lock(); let c = pending; pending = nil; lock.unlock()
        c?.resume(throwing: e)
    }

    func send(_ text: String, timeout: TimeInterval, countTurn: Bool = true) async throws -> String {
        // Espera que o aquecimento termine, se ainda estiver a correr.
        if countTurn { while !ready && isAlive { try await Task.sleep(nanoseconds: 50_000_000) } }
        guard isAlive else { throw EngineError("O Claude Code não está a correr.") }
        let msg: [String: Any] = ["type": "user", "message": ["role": "user", "content": text]]
        var line = try JSONSerialization.data(withJSONObject: msg)
        line.append(0x0A)
        let result: String = try await withCheckedThrowingContinuation { cont in
            lock.lock(); pendingID += 1; let myID = pendingID; pending = cont; lock.unlock()
            input.fileHandleForWriting.write(line)
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self else { return }
                self.lock.lock(); let stillMine = self.pendingID == myID && self.pending != nil; self.lock.unlock()
                if stillMine { self.fail(EngineError("O Claude Code demorou demasiado a responder.")) }
            }
        }
        if countTurn { turns += 1 }
        return result
    }

    func terminate() {
        output.fileHandleForReading.readabilityHandler = nil
        if process.isRunning { process.terminate() }
    }
}

/// Executa blocos assíncronos um de cada vez.
actor AsyncGate {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func run<T>(_ body: () async throws -> T) async rethrows -> T {
        while busy { await withCheckedContinuation { waiters.append($0) } }
        busy = true
        defer {
            busy = false
            if !waiters.isEmpty { waiters.removeFirst().resume() }
        }
        return try await body()
    }
}
