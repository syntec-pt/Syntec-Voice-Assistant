import AVFoundation
import AudioToolbox
import Combine
import CoreAudio

struct MicrophoneDevice: Identifiable, Equatable {
    let deviceID: AudioDeviceID
    let uid: String
    let name: String
    var id: String { uid }
}

/// Os IDs só vivem em memória. A preferência persistida é sempre o UID do dispositivo.
final class MicrophoneDevices: ObservableObject {
    static let shared = MicrophoneDevices()
    @Published private(set) var devices: [MicrophoneDevice] = []
    private var listener: AudioObjectPropertyListenerBlock?
    private var reloading = false
    private let listenerQueue = AudioOperationQueue("microfones.observação")

    init() {
        reload()
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.reload() }
        self.listener = listener
        listenerQueue.submit {
            var property = Self.address(kAudioHardwarePropertyDevices)
            let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &property, .main, listener)
            if status != noErr { DiagLog.write("microfone: não foi possível observar os dispositivos (\(status))") }
        } completion: { _ in }
    }

    deinit {
        if let listener {
            listenerQueue.submit(alwaysRun: true) {
                var property = Self.address(kAudioHardwarePropertyDevices)
                AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &property, .main, listener)
            } completion: { _ in }
        }
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func string(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var property = address(selector)
        var result: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &property, 0, nil, &size, &result) == noErr else { return nil }
        return result?.takeRetainedValue() as String?
    }

    static func inputs() -> [MicrophoneDevice] {
        dispatchPrecondition(condition: .notOnQueue(.main))
        var property = address(kAudioHardwarePropertyDevices), size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &property, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        let status = ids.withUnsafeMutableBytes { AudioObjectGetPropertyData(system, &property, 0, nil, &size, $0.baseAddress!) }
        guard status == noErr else { return [] }
        return ids.compactMap { device in
            var streams = address(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput)
            var bytes: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &bytes) == noErr, bytes > 0,
                  let uid = string(device, kAudioDevicePropertyDeviceUID),
                  let name = string(device, kAudioObjectPropertyName) else { return nil }
            return MicrophoneDevice(deviceID: device, uid: uid, name: name)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func reload() {
        guard !reloading else { return }; reloading = true
        Task { @MainActor in
            defer { self.reloading = false }
            do {
                let devices = try await AudioOperationQueue("microfones.lista").run { Self.inputs() }
                self.devices = devices
            } catch { DiagLog.write("microfone: enumeração indisponível: \(error.localizedDescription)") }
        }
    }

    static func defaultInput() -> AudioDeviceID {
        dispatchPrecondition(condition: .notOnQueue(.main))
        var property = address(kAudioHardwarePropertyDefaultInputDevice)
        var device = AudioDeviceID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &property, 0, nil, &size, &device) == noErr else {
            return AudioDeviceID(kAudioObjectUnknown)
        }
        return device
    }

    static func resolve(uid: String, devices: [MicrophoneDevice], defaultDevice: AudioDeviceID) -> AudioDeviceID {
        devices.first { $0.uid == uid }?.deviceID ?? defaultDevice
    }

    /// Tem de correr antes de consultar o formato, instalar a captura ou preparar o motor.
    static func configure(_ node: AVAudioInputNode, uid: String) throws {
        dispatchPrecondition(condition: .notOnQueue(.main))
        let devices = inputs(), fallback = defaultInput()
        var device = resolve(uid: uid, devices: devices, defaultDevice: fallback)
        if !uid.isEmpty && !devices.contains(where: { $0.uid == uid }) {
            DiagLog.write("microfone: UID escolhido indisponível, a usar o predefinido do sistema")
        }
        guard device != kAudioObjectUnknown, let unit = node.audioUnit else {
            throw EngineError("Nenhum microfone disponível.")
        }
        let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global, 0, &device, UInt32(MemoryLayout<AudioDeviceID>.size))
        guard status == noErr else { throw EngineError("Não foi possível selecionar o microfone (\(status)).") }
    }
}
