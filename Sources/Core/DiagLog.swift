import Foundation

/// Registo de diagnóstico local (Application Support/Syntec Voice Assistant/diagnostico.log). Nunca regista texto ditado nem teclas.
enum DiagLog {
    private static let lock = NSLock()
    private static let url = AppPaths.support.appendingPathComponent("diagnostico.log")
    static func write(_ msg: String) {
        lock.lock(); defer { lock.unlock() }
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(msg)\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else { try? Data(line.utf8).write(to: url) }
    }
}
