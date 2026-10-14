import CoreAudio
import Foundation

/// Silencia a saída de som do Mac durante o ditado e repõe o estado anterior no fim.
enum SystemAudio {
    private static var mutedByUs = false
    private static var savedVolume: Float32?
    private static var device: AudioDeviceID = 0

    private static func defaultOutput() -> AudioDeviceID? {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return id
    }

    private static func addr(_ sel: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }

    static func mute() {
        guard !mutedByUs, let dev = defaultOutput() else { return }
        device = dev
        var a = addr(kAudioDevicePropertyMute)
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectHasProperty(dev, &a), AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &muted) == noErr {
            if muted == 1 { return } // já estava sem som: não mexer
            var one: UInt32 = 1
            if AudioObjectSetPropertyData(dev, &a, 0, nil, size, &one) == noErr { mutedByUs = true; return }
        }
        // Dispositivo sem "mute": baixa o volume a zero e guarda o anterior.
        var v = addr(kAudioDevicePropertyVolumeScalar)
        var vol: Float32 = 0
        var vsize = UInt32(MemoryLayout<Float32>.size)
        if AudioObjectHasProperty(dev, &v), AudioObjectGetPropertyData(dev, &v, 0, nil, &vsize, &vol) == noErr, vol > 0 {
            var zero: Float32 = 0
            if AudioObjectSetPropertyData(dev, &v, 0, nil, vsize, &zero) == noErr { savedVolume = vol; mutedByUs = true }
        }
    }

    static func restore() {
        guard mutedByUs else { return }
        mutedByUs = false
        if let vol = savedVolume {
            var v = addr(kAudioDevicePropertyVolumeScalar)
            var value = vol
            AudioObjectSetPropertyData(device, &v, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
            savedVolume = nil
        } else {
            var a = addr(kAudioDevicePropertyMute)
            var zero: UInt32 = 0
            AudioObjectSetPropertyData(device, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &zero)
        }
    }
}
