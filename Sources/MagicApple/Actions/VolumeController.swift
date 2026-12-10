import CoreAudio
import Foundation

// kAudioHardwareServiceDeviceProperty_VirtualMainVolume ('vmvc'), absent from the CLT SDK headers.
private let virtualMainVolume: AudioObjectPropertySelector = 0x766D7663

/// Read-only CoreAudio volume probe for --volume-selftest. All slider changes
/// go through ⇧⌥ media-key events (KeySynth) so macOS shows its own HUD.
enum VolumeController {
    static func currentVolume() -> Double? {
        guard let dev = defaultDevice() else { return nil }
        var addr = AudioObjectPropertyAddress(
            mSelector: virtualMainVolume, mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain)
        if !AudioObjectHasProperty(dev, &addr) {
            addr.mSelector = kAudioDevicePropertyVolumeScalar
        }
        var v = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &v) == noErr else { return nil }
        return Double(v)
    }

    /// One-shot write used by --volume-bench to position/restore the volume.
    static func setImmediate(_ v: Double) {
        guard let dev = defaultDevice() else { return }
        var addr = AudioObjectPropertyAddress(
            mSelector: virtualMainVolume, mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain)
        if !AudioObjectHasProperty(dev, &addr) {
            addr.mSelector = kAudioDevicePropertyVolumeScalar
        }
        var f = Float32(v)
        AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &f)
    }

    private static func defaultDevice() -> AudioDeviceID? {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return id
    }
}
