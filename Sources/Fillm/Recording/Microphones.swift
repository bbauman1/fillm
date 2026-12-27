import AVFoundation

struct MicrophoneChoice: Equatable, Sendable {
    var id: String
    var name: String
}

enum Microphones {
    static var all: [MicrophoneChoice] {
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified).devices
        var ids = Set<String>(), names: [String: Int] = [:]
        return found.filter { ids.insert($0.uniqueID).inserted }.map { device in
            let count = names[device.localizedName, default: 0] + 1
            names[device.localizedName] = count
            return MicrophoneChoice(id: device.uniqueID, name: count == 1 ? device.localizedName : "\(device.localizedName) \(count)")
        }
    }

    static var usual: MicrophoneChoice? {
        AVCaptureDevice.default(for: .audio).map { MicrophoneChoice(id: $0.uniqueID, name: $0.localizedName) }
    }

    static var preferred: AVCaptureDevice? {
        guard let id = Settings.shared.microphone, let device = AVCaptureDevice(uniqueID: id), device.isConnected, device.hasMediaType(.audio) else { return nil }
        return device
    }

    static var device: AVCaptureDevice? { preferred ?? AVCaptureDevice.default(for: .audio) }

    static var seen: [MicrophoneChoice] { all + [usual].compactMap { $0 } }
}
