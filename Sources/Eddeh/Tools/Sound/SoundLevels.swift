import CoreAudio
import Foundation

/// One side of the Mac's sound, as the home's Sound row shows it: the
/// device macOS is using and its level.
struct SoundLevel: Equatable {
    /// 0 when there is no such device (a Mac with no microphone).
    var device: AudioObjectID = 0
    var name = ""
    /// 0...1. nil when the device has no level of its own to set, such as
    /// a display's speakers over DisplayPort or HDMI.
    var value: Double?
    /// The device's own mute is on.
    var muted = false
    /// The device has a mute of its own that can be set. One without it
    /// (some USB microphones) is muted by taking its level to 0.
    var canMute = false

    var exists: Bool { device != 0 }
    /// What the mute button shows as on.
    var muteOn: Bool { canMute ? muted : value == 0 }
    /// The mute button can do something.
    var mutable: Bool { canMute || value != nil }
}

/// The volume and the microphone level of the devices macOS is using
/// (Ahmed, 2026-12-12: "sound/mic also gets a row"). These are the two
/// sliders of System Settings > Sound, read and set through CoreAudio; no
/// permission is needed and nothing is listened to.
///
/// macOS has no simple notice for "the volume changed", so while the panel
/// is open the levels are read once a second (`setLive`), which also
/// follows the volume keys and a change of device.
@MainActor
final class SoundLevels: ObservableObject {
    static let shared = SoundLevels()

    @Published private(set) var output = SoundLevel()
    @Published private(set) var input = SoundLevel()

    private var timer: Timer?
    /// When a slider or a mute button was last used. A read right after it
    /// could still give the state from before and pull the control back.
    private var lastSet = Date.distantPast
    /// The level a device without a mute of its own had before its mute
    /// button took it to 0, by device and side, to put back on unmute.
    private var levelBeforeMute: [String: Double] = [:]

    private init() {
        refresh(force: true)
    }

    /// The panel opened or closed.
    func setLive(_ live: Bool) {
        timer?.invalidate()
        timer = nil
        guard live else { return }
        refresh(force: true)
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { SoundLevels.shared.refresh() }
        }
        timer?.tolerance = 0.2
    }

    func refresh(force: Bool = false) {
        guard force || Date().timeIntervalSince(lastSet) > 0.5 else { return }
        let out = SoundDevice.read(input: false)
        if out != output { output = out }
        let mic = SoundDevice.read(input: true)
        if mic != input { input = mic }
    }

    /// From the volume slider. Raising it from a muted device unmutes it,
    /// as the volume keys do.
    func setVolume(_ value: Double) {
        set(value, input: false)
    }

    /// From the microphone slider.
    func setMicrophone(_ value: Double) {
        set(value, input: true)
    }

    /// From the mute button before a slider (Ahmed, 2026-12-12: "add mute
    /// before speaker and mic"). The device's own mute where it has one,
    /// as the mute key does for the speakers; else its level goes to 0 and
    /// comes back to what it was (a half when that isn't known).
    func toggleMute(input isInput: Bool) {
        setMuted(!(isInput ? input : output).muteOn, input: isInput)
    }

    func setMuted(_ on: Bool, input isInput: Bool) {
        var level = isInput ? input : output
        guard level.exists, level.mutable, level.muteOn != on else { return }
        lastSet = Date()
        let key = "\(level.device)-\(isInput ? "in" : "out")"
        if level.canMute {
            SoundDevice.setMuted(on, device: level.device, input: isInput)
            level.muted = on
        } else {
            let value: Double
            if on {
                if let now = level.value, now > 0 { levelBeforeMute[key] = now }
                value = 0
            } else {
                value = levelBeforeMute[key] ?? 0.5
            }
            level.value = value
            SoundDevice.setLevel(value, device: level.device, input: isInput)
        }
        if isInput { input = level } else { output = level }
    }

    private func set(_ value: Double, input isInput: Bool) {
        var level = isInput ? input : output
        guard level.exists, level.value != nil else { return }
        let value = min(max(value, 0), 1)
        lastSet = Date()
        level.value = value
        if level.muted, value > 0 {
            SoundDevice.setMuted(false, device: level.device, input: isInput)
            level.muted = false
        }
        if isInput { input = level } else { output = level }
        SoundDevice.setLevel(value, device: level.device, input: isInput)
    }
}

/// CoreAudio's calls for a device's name, level and mute.
enum SoundDevice {
    /// The level System Settings' sliders move ("virtual main volume"),
    /// then the plain volume of the device's main element for a device
    /// without it. The first is written by its four letters ('vmvc'): the
    /// SDK's name for it changed in macOS 12.
    private static let levelSelectors: [AudioObjectPropertySelector] = [0x766D_7663, kAudioDevicePropertyVolumeScalar]

    private static func property(_ selector: AudioObjectPropertySelector, input: Bool?) -> AudioObjectPropertyAddress {
        let scope: AudioObjectPropertyScope
        switch input {
        case .some(true): scope = kAudioDevicePropertyScopeInput
        case .some(false): scope = kAudioDevicePropertyScopeOutput
        case .none: scope = kAudioObjectPropertyScopeGlobal
        }
        return AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    /// The device macOS plays through or records from, with its name,
    /// level and mute.
    static func read(input: Bool) -> SoundLevel {
        guard let device = defaultDevice(input: input) else { return SoundLevel() }
        return SoundLevel(device: device, name: name(of: device), value: level(of: device, input: input),
                          muted: isMuted(device, input: input), canMute: canMute(device, input: input))
    }

    static func defaultDevice(input: Bool) -> AudioObjectID? {
        var address = property(input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
                               input: nil)
        var device = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr && device != 0 ? device : nil
    }

    static func name(of device: AudioObjectID) -> String {
        var address = property(kAudioObjectPropertyName, input: nil)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr, let name else { return "" }
        return name.takeRetainedValue() as String
    }

    /// The first of `levelSelectors` this device has and lets be set.
    private static func levelAddress(of device: AudioObjectID, input: Bool) -> AudioObjectPropertyAddress? {
        for selector in levelSelectors {
            var address = property(selector, input: input)
            guard AudioObjectHasProperty(device, &address) else { continue }
            var settable: DarwinBoolean = false
            if AudioObjectIsPropertySettable(device, &address, &settable) == noErr, settable.boolValue { return address }
        }
        return nil
    }

    static func level(of device: AudioObjectID, input: Bool) -> Double? {
        guard var address = levelAddress(of: device, input: input) else { return nil }
        var value = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return Double(min(max(value, 0), 1))
    }

    static func setLevel(_ level: Double, device: AudioObjectID, input: Bool) {
        guard var address = levelAddress(of: device, input: input) else { return }
        var value = Float32(min(max(level, 0), 1))
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
    }

    static func isMuted(_ device: AudioObjectID, input: Bool) -> Bool {
        var address = property(kAudioDevicePropertyMute, input: input)
        guard AudioObjectHasProperty(device, &address) else { return false }
        var muted = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &muted) == noErr else { return false }
        return muted != 0
    }

    /// The device has a mute for this side and lets it be set.
    static func canMute(_ device: AudioObjectID, input: Bool) -> Bool {
        var address = property(kAudioDevicePropertyMute, input: input)
        guard AudioObjectHasProperty(device, &address) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(device, &address, &settable) == noErr && settable.boolValue
    }

    static func setMuted(_ muted: Bool, device: AudioObjectID, input: Bool) {
        var address = property(kAudioDevicePropertyMute, input: input)
        guard AudioObjectHasProperty(device, &address) else { return }
        var value: UInt32 = muted ? 1 : 0
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }
}
