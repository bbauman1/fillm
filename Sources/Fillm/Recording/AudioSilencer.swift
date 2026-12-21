import AppKit
import CoreAudio
import Synchronization

/// Pauses Spotify and Music and mutes the speakers while recording, then puts
/// everything back. Muting covers what can't be paused, such as a browser tab.
final class AudioSilencer: Sendable {
    static let shared = AudioSilencer()

    /// What an output device looked like before we silenced it.
    struct Saved: Codable {
        let deviceUID: String
        /// Set if we used the mute switch.
        var mute: UInt32?
        /// Set if the device has no mute switch: volume by channel element.
        var volumes: [UInt32: Float32] = [:]
    }

    // Separate queues: a script can block on the macOS permission prompt, and
    // that must never delay muting or unmuting.
    private let audioQueue = DispatchQueue(label: "fillm.audio", qos: .userInitiated)
    private let playerQueue = DispatchQueue(label: "fillm.players", qos: .userInitiated)
    private let active = Mutex(false)
    private let pausedPlayers = Mutex<[String]>([])
    private static let key = "silencedOutputs"
    private static let deniedKey = "cantPausePlayers"

    /// Fillm isn't allowed to control Spotify or Music.
    static var cantPausePlayers: Bool { UserDefaults.standard.bool(forKey: deniedKey) }

    /// Returns immediately; the work happens in the background.
    func begin() {
        audioQueue.async { [self] in
            guard !active.withLock({ $0 }) else { return }
            active.withLock { $0 = true }
            muteDefaultOutput()
            playerQueue.async { self.pausePlayers() }
        }
    }

    /// Restores the volume, then resumes the players we paused.
    func end() {
        audioQueue.async { [self] in finish() }
    }

    /// Like `end`, but waits. For quitting in the middle of a recording.
    func endNow() {
        audioQueue.sync { finish() }
        let done = DispatchSemaphore(value: 0)
        playerQueue.async { done.signal() }
        _ = done.wait(timeout: .now() + 2)
    }

    /// Undoes a mute left behind by a crash.
    func recover() {
        audioQueue.async { [self] in if !active.withLock({ $0 }) { restoreOutputs() } }
    }

    private func finish() {
        guard active.withLock({ $0 }) else { return }
        active.withLock { $0 = false }
        restoreOutputs()
        playerQueue.async { self.resumePlayers() }
    }

    // MARK: Players

    private func pausePlayers() {
        var paused: [String] = []
        for id in ["com.spotify.client", "com.apple.Music"] {
            // Scripting an app that isn't running would launch it.
            guard !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else { continue }
            let didPause = run("""
                tell application id "\(id)"
                    if player state is playing then
                        pause
                        return true
                    end if
                end tell
                return false
                """)
            if didPause { paused.append(id) }
        }
        pausedPlayers.withLock { [paused] in $0 = paused }
    }

    private func resumePlayers() {
        let paused = pausedPlayers.withLock { players in
            defer { players = [] }
            return players
        }
        for id in paused where !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty {
            _ = run("tell application id \"\(id)\" to play\nreturn true")
        }
    }

    private func run(_ source: String) -> Bool {
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        // macOS asks once. If that was denied, the speakers are still muted.
        let denied = error?[NSAppleScript.errorNumber] as? Int == -1743
        if denied || error == nil { UserDefaults.standard.set(denied, forKey: Self.deniedKey) }
        if let error { NSLog("Fillm: could not control player: \(error)") }
        return error == nil && result?.booleanValue == true
    }

    // MARK: Output device

    private func muteDefaultOutput() {
        restoreOutputs() // anything left over, so we never save our own mute as the original state
        guard let device = defaultOutput(), let uid = uid(of: device) else { return }
        var saved = Saved(deviceUID: uid)
        let mute = address(kAudioDevicePropertyMute)
        if isSettable(device, mute), let current: UInt32 = read(device, mute, 0) {
            if current != 0 { return } // already muted by the user
            saved.mute = current
        } else {
            let main = kAudioObjectPropertyElementMain
            let elements = isSettable(device, address(kAudioDevicePropertyVolumeScalar, main)) ? [main] : [1, 2]
            for e in elements {
                let volume = address(kAudioDevicePropertyVolumeScalar, e)
                if isSettable(device, volume), let v: Float32 = read(device, volume, 0) { saved.volumes[e] = v }
            }
            if saved.volumes.isEmpty { return }
        }
        // Save first, so a crash right after muting can still be undone.
        pending = pending + [saved]
        if saved.mute != nil {
            write(device, mute, UInt32(1))
        } else {
            for e in saved.volumes.keys { write(device, address(kAudioDevicePropertyVolumeScalar, e), Float32(0)) }
        }
    }

    private func restoreOutputs() {
        var left: [Saved] = []
        for saved in pending {
            // A device that is unplugged right now is restored another time.
            guard let device = allDevices().first(where: { uid(of: $0) == saved.deviceUID }) else {
                left.append(saved)
                continue
            }
            if let mute = saved.mute { write(device, address(kAudioDevicePropertyMute), mute) }
            for (e, v) in saved.volumes { write(device, address(kAudioDevicePropertyVolumeScalar, e), v) }
        }
        pending = left
    }

    /// Only used on `audioQueue`.
    private var pending: [Saved] {
        get {
            guard let data = UserDefaults.standard.data(forKey: Self.key) else { return [] }
            return (try? JSONDecoder().decode([Saved].self, from: data)) ?? []
        }
        set {
            if newValue.isEmpty {
                UserDefaults.standard.removeObject(forKey: Self.key)
            } else {
                UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: Self.key)
            }
        }
    }

    // MARK: CoreAudio helpers

    private func address(_ selector: AudioObjectPropertySelector,
                         _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
                         scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    private func isSettable(_ id: AudioObjectID, _ addr: AudioObjectPropertyAddress) -> Bool {
        var addr = addr
        var settable: DarwinBoolean = false
        return AudioObjectHasProperty(id, &addr)
            && AudioObjectIsPropertySettable(id, &addr, &settable) == noErr && settable.boolValue
    }

    private func read<T: BitwiseCopyable>(_ id: AudioObjectID, _ addr: AudioObjectPropertyAddress, _ initial: T) -> T? {
        var addr = addr, value = initial, size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr ? value : nil
    }

    private func write<T: BitwiseCopyable>(_ id: AudioObjectID, _ addr: AudioObjectPropertyAddress, _ value: T) {
        var addr = addr, value = value
        let status = AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<T>.size), &value)
        if status != noErr { NSLog("Fillm: could not change the output volume (status \(status))") }
    }

    private func defaultOutput() -> AudioDeviceID? {
        let addr = address(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        guard let id: AudioDeviceID = read(AudioObjectID(kAudioObjectSystemObject), addr, 0), id != 0 else { return nil }
        return id
    }

    private func allDevices() -> [AudioDeviceID] {
        var addr = address(kAudioHardwarePropertyDevices, scope: kAudioObjectPropertyScopeGlobal)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        return AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr ? ids : []
    }

    private func uid(of id: AudioDeviceID) -> String? {
        var addr = address(kAudioDevicePropertyDeviceUID, scope: kAudioObjectPropertyScopeGlobal)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(id, &addr, 0, nil, &size, $0) }
        return status == noErr ? value?.takeRetainedValue() as String? : nil
    }
}
