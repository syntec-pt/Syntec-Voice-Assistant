import Foundation

enum MicrophoneTests {
    static func run() -> Bool {
        let devices = [MicrophoneDevice(deviceID: 12, uid: "mac", name: "Microfone do Mac"),
                       MicrophoneDevice(deviceID: 42, uid: "usb", name: "Microfone USB")]
        let selected = MicrophoneDevices.resolve(uid: "usb", devices: devices, defaultDevice: 12)
        let missing = MicrophoneDevices.resolve(uid: "desligado", devices: devices, defaultDevice: 12)
        let system = MicrophoneDevices.resolve(uid: "", devices: devices, defaultDevice: 12)
        let changed = MicrophoneDevices.resolve(uid: "usb", devices: [MicrophoneDevice(deviceID: 99, uid: "usb", name: "USB")], defaultDevice: 12)
        let ok = selected == 42 && missing == 12 && system == 12 && changed == 99
        print("\(ok ? "OK" : "FALHA") UID: seleção, reserva no predefinido e ID alterado")
        return ok
    }
}
