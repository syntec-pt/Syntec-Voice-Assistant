import CoreAudio
import Foundation

/// A lease mantém o dispositivo e os valores exatos. Um HAL preso não recebe outra lease.
@MainActor
enum SystemAudio {
    private static var session: SystemAudioSession?
    /// Uma só fila para todas as sessões: o silenciar seguinte corre depois da reposição anterior.
    fileprivate static let lane = AudioOperationQueue("som.saída")

    static func mute() {
        guard session.map({ $0.isEnded }) ?? true else {
            DiagLog.write("som: não silenciado (motivo: erro operação anterior pendente)"); return
        }
        let current = SystemAudioSession(); session = current
        Task {
            do { try await current.lane.run { current.mute() } }
            catch { DiagLog.write("som: não silenciado (motivo: erro tempo-limite)") }
        }
    }
    static func restore() {
        guard let current = session else { return }
        _ = current.end()
        Task {
            try? await current.lane.run(alwaysRun: true) {
                if current.restore() {
                    Task { @MainActor in if session === current { session = nil } }
                }
            }
        }
    }
}

private final class SystemAudioSession: @unchecked Sendable {
    var lane: AudioOperationQueue { SystemAudio.lane }
    private let lock = NSLock()
    private var ended = false
    private var device: AudioDeviceID = 0
    private var saved: [(AudioObjectPropertyAddress, Float32)] = []
    private var usingMute = false
    func end() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !ended else { return false }; ended = true; return true
    }
    var isEnded: Bool { lock.lock(); defer { lock.unlock() }; return ended }
    private func address(_ selector: AudioObjectPropertySelector, _ element: UInt32) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
    }
    private func read(_ address: inout AudioObjectPropertyAddress) throws -> Float32 {
        var size: UInt32 = 4
        if usingMute {
            var value: UInt32 = 0
            let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
            guard status == noErr else { throw NSError(domain: "CoreAudio", code: Int(status)) }
            return Float32(value)
        }
        var value: Float32 = 0
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
        guard status == noErr else { throw NSError(domain: "CoreAudio", code: Int(status)) }
        return value
    }
    private func set(_ address: inout AudioObjectPropertyAddress, _ value: Float32) throws {
        let status: OSStatus
        if usingMute {
            var raw = UInt32(value)
            status = AudioObjectSetPropertyData(device, &address, 0, nil, 4, &raw)
        } else {
            var raw = value
            status = AudioObjectSetPropertyData(device, &address, 0, nil, 4, &raw)
        }
        guard status == noErr else { throw NSError(domain: "CoreAudio", code: Int(status)) }
    }
    func mute() {
        dispatchPrecondition(condition: .notOnQueue(.main))
        guard !isEnded else { return }
        var property = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &property, 0, nil, &size, &device)
        guard status == noErr, device != 0 else {
            DiagLog.write("som: não silenciado (motivo: erro \(status))"); return
        }
        do {
            for selector in [kAudioDevicePropertyMute, kAudioDevicePropertyVolumeScalar] {
                usingMute = selector == kAudioDevicePropertyMute
                var main = address(selector, kAudioObjectPropertyElementMain)
                let elements: [UInt32] = AudioObjectHasProperty(device, &main) ? [kAudioObjectPropertyElementMain] : [1, 2]
                var properties = elements.map { address(selector, $0) }.filter { item in
                    var item = item; return AudioObjectHasProperty(device, &item)
                }
                guard !properties.isEmpty else { continue }
                var settable = true
                for i in properties.indices {
                    var writable: DarwinBoolean = false
                    let error = AudioObjectIsPropertySettable(device, &properties[i], &writable)
                    if error != noErr || !writable.boolValue { settable = false }
                }
                guard settable else { continue }
                let values = try properties.indices.map { try read(&properties[$0]) }
                let silent: Float32 = usingMute ? 1 : 0
                if values.allSatisfy({ $0 == silent }) {
                    DiagLog.write("som: não silenciado (motivo: já estava sem som)"); return
                }
                for i in properties.indices where values[i] != silent {
                    try set(&properties[i], silent)
                    saved.append((properties[i], values[i]))
                }
                DiagLog.write("som: silenciado (\(usingMute ? "mute" : "volume"))")
                if isEnded { restore() }
                return
            }
            DiagLog.write("som: não silenciado (motivo: dispositivo sem controlo)")
        } catch {
            DiagLog.write("som: não silenciado (motivo: erro \((error as NSError).code))")
            restore()
        }
    }
    @discardableResult func restore() -> Bool {
        dispatchPrecondition(condition: .notOnQueue(.main))
        guard !saved.isEmpty else { return true }
        var remaining: [(AudioObjectPropertyAddress, Float32)] = []
        for (var property, value) in saved {
            do { try set(&property, value) }
            catch {
                remaining.append((property, value))
                DiagLog.write("som: reposição falhou (erro \((error as NSError).code))")
            }
        }
        saved = remaining
        if saved.isEmpty { DiagLog.write("som: reposto") }
        return saved.isEmpty
    }
}
