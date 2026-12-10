import CoreAudio
import Foundation

// kAudioHardwareServiceDeviceProperty_VirtualMainVolume ('vmvc'), absent from the CLT SDK headers.
private let virtualMainVolume: AudioObjectPropertySelector = 0x766D7663

final class VolumeController {
    private var defaultDevice: AudioDeviceID? {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return id
    }

    var volume: Double? {
        guard let dev = defaultDevice else { return nil }
        var v = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: virtualMainVolume,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &v) == noErr else { return nil }
        return Double(v)
    }

    func set(_ v: Double) {
        guard let dev = defaultDevice else { return }
        var val = Float32(min(max(v, 0), 1))
        var addr = AudioObjectPropertyAddress(
            mSelector: virtualMainVolume,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        if !AudioObjectHasProperty(dev, &addr) {
            addr.mSelector = kAudioDevicePropertyVolumeScalar
        }
        if AudioObjectHasProperty(dev, &addr) {
            AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &val)
        }
    }

    var isMuted: Bool {
        guard let dev = defaultDevice else { return false }
        var m = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &m) == noErr else { return false }
        return m != 0
    }

    func unmute() {
        guard let dev = defaultDevice else { return }
        var m = UInt32(0)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        if AudioObjectHasProperty(dev, &addr) {
            AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &m)
        }
    }
}
