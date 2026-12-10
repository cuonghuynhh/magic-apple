import QuartzCore
import CoreAudio
import Foundation
import MagicCore

// kAudioHardwareServiceDeviceProperty_VirtualMainVolume ('vmvc'), absent from the CLT SDK headers.
private let virtualMainVolume: AudioObjectPropertySelector = 0x766D7663

final class VolumeController {
    private let queue = DispatchQueue(label: "dev.magicapple.MagicApple.volume",
                                      qos: .userInteractive)
    private var device: AudioDeviceID?
    private var addr: AudioObjectPropertyAddress?
    private let pending = Coalescer<Double>()

    private(set) var setsPerformed = 0
    private var setDurationSum = 0.0
    private var setDurationMax = 0.0

    /// Resolve output device + volume address once; returns current volume,
    /// nil if unsupported. Unmute is enqueued before the first set.
    func beginGesture() -> Double? {
        guard let dev = Self.defaultDevice() else { return nil }
        var a = AudioObjectPropertyAddress(
            mSelector: virtualMainVolume,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        if !AudioObjectHasProperty(dev, &a) {
            a.mSelector = kAudioDevicePropertyVolumeScalar
        }
        guard AudioObjectHasProperty(dev, &a) else { return nil }
        guard let v = Self.read(dev, &a) else { return nil }
        device = dev
        addr = a
        setsPerformed = 0
        setDurationSum = 0
        setDurationMax = 0
        queue.async { [weak self] in
            guard let self, self.device == dev else { return }
            self.unmuteLocked(dev: dev)
            self.drain()
        }
        return v
    }

    func endGesture() {
        device = nil
        addr = nil
    }

    /// Latest-wins coalesced set; never queues more than one outstanding write.
    func setVolume(_ v: Double) {
        pending.put(min(max(v, 0), 1))
        queue.async { self.drain() }
    }

    /// (sets, mean ms, max ms) since beginGesture.
    func setStats() -> (Int, Double, Double) {
        let mean = setsPerformed > 0 ? setDurationSum / Double(setsPerformed) * 1000 : 0
        return (setsPerformed, mean, setDurationMax * 1000)
    }

    private func drain() {
        while var v = pending.take() {
            guard let dev = device, var a = addr else { continue }
            v = min(max(v, 0), 1)
            var val = Float32(v)
            let t0 = CACurrentMediaTime()
            AudioObjectSetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &val)
            let d = CACurrentMediaTime() - t0
            setsPerformed += 1
            setDurationSum += d
            setDurationMax = max(setDurationMax, d)
        }
    }

    private func unmuteLocked(dev: AudioDeviceID) {
        var m = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var a = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(dev, &a),
              AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &m) == noErr, m != 0 else { return }
        m = 0
        AudioObjectSetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &m)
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

    private static func read(_ dev: AudioDeviceID, _ addr: inout AudioObjectPropertyAddress) -> Double? {
        var v = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &v) == noErr else { return nil }
        return Double(v)
    }
}
