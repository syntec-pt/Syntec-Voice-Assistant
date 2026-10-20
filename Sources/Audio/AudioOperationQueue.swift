import Foundation

/// Um bloqueio do driver não pode prender o MainActor nem outra captura.
/// O prazo resolve só a espera: não tenta interromper código dentro do Core Audio.
final class AudioOperationQueue: @unchecked Sendable {
    private let queue: DispatchQueue
    private let name: String
    init(_ name: String) {
        self.name = name
        queue = DispatchQueue(label: "agency.syntec.\(name)", qos: .userInitiated)
    }

    func run<T>(timeout: Double = 3, alwaysRun: Bool = false, _ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            submit(timeout: timeout, alwaysRun: alwaysRun, operation) { continuation.resume(with: $0) }
        }
    }

    /// Enfileira imediatamente: útil para manter a ordem de instalação e remoção de listeners.
    func submit<T>(timeout: Double = 3, alwaysRun: Bool = false, _ operation: @escaping @Sendable () throws -> T,
                   completion: @escaping (Result<T, Error>) -> Void) {
        let result = AudioOperationResult<T>(completion)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) {
            if result.resolve(.failure(AudioOperationTimeout())) {
                DiagLog.write("\(self.name): tempo-limite, captura perdida; abandonar motor/fila")
            }
        }
        queue.async {
            dispatchPrecondition(condition: .notOnQueue(.main))
            guard alwaysRun || result.isPending else { return }
            _ = result.resolve(Result { try operation() })
        }
    }
}

struct AudioOperationTimeout: LocalizedError {
    var errorDescription: String? { "O dispositivo de áudio não respondeu a tempo. Tenta outra vez." }
}

private final class AudioOperationResult<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var completion: ((Result<T, Error>) -> Void)?
    init(_ completion: @escaping (Result<T, Error>) -> Void) { self.completion = completion }
    var isPending: Bool { lock.lock(); defer { lock.unlock() }; return completion != nil }
    @discardableResult func resolve(_ value: Result<T, Error>) -> Bool {
        lock.lock()
        let pending = completion; completion = nil
        lock.unlock()
        pending?(value)
        return pending != nil
    }
}
