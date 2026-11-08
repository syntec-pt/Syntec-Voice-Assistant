import CoreAudio
import Foundation

/// Consultas HAL sem interface. Os valores UInt32 são definidos nos headers de Core Audio.
enum AudioInputProcesses {
    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }
    private static func value(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var property = address(selector), size = UInt32(MemoryLayout<UInt32>.size), result: UInt32 = 0
        guard AudioObjectGetPropertyData(object, &property, 0, nil, &size, &result) == noErr else { return nil }
        return result
    }
    static func inputBundleIDs() throws -> Set<String> {
        dispatchPrecondition(condition: .notOnQueue(.main))
        var property = address(kAudioHardwarePropertyProcessObjectList), size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        let sizeStatus = AudioObjectGetPropertyDataSize(system, &property, 0, nil, &size)
        guard sizeStatus == noErr else { throw NSError(domain: "CoreAudio", code: Int(sizeStatus)) }
        guard size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        let status = objects.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(system, &property, 0, nil, &size, $0.baseAddress!)
        }
        guard status == noErr else { throw NSError(domain: "CoreAudio", code: Int(status)) }
        var ids = Set<String>()
        for object in objects {
            guard let running = value(object, kAudioProcessPropertyIsRunningInput) else {
                throw EngineError("Não foi possível consultar o microfone dos processos de áudio.")
            }
            guard running == 1 else { continue }
            var bundleProperty = address(kAudioProcessPropertyBundleID)
            var bundle: Unmanaged<CFString>?
            var bundleSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            let bundleStatus = AudioObjectGetPropertyData(object, &bundleProperty, 0, nil, &bundleSize, &bundle)
            guard bundleStatus == noErr, let bundle else {
                throw NSError(domain: "CoreAudio", code: Int(bundleStatus))
            }
            ids.insert(bundle.takeRetainedValue() as String)
        }
        return ids
    }
}
