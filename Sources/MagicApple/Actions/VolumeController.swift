import CoreAudio
import Foundation
import MagicCore
import QuartzCore

// kAudioHardwareServiceDeviceProperty_VirtualMainVolume ('vmvc'), absent from the CLT SDK headers.
private let virtualMainVolume: AudioObjectPropertySelector = 0x766D7663
private let outputScope = kAudioDevicePropertyScopeOutput

/// Immutable resolved CoreAudio target for one gesture; safe to hand across queues.
struct VolumeTarget {
    var write: [AudioObjectPropertyAddress]
    var read: AudioObjectPropertyAddress
    var mute: AudioObjectPropertyAddress
    let device: AudioDeviceID
}

/// Per-gesture state; counter fields are written on the volume queue and read
/// on main after the gesture ends (approximate is fine for diagnostics).
final class VolumeGesture {
    let target: VolumeTarget
    let startVolume: Double
    var setsPerformed = 0
    var setDurationSum = 0.0
    var setDurationMax = 0.0

    init(target: VolumeTarget, startVolume: Double) {
        self.target = target
        self.startVolume = startVolume
    }

    func setStats() -> (Int, Double, Double) {
        let mean = setsPerformed > 0 ? setDurationSum / Double(setsPerformed) * 1000 : 0
        return (setsPerformed, mean, setDurationMax * 1000)
    }
}

final class VolumeController {
    private let queue = DispatchQueue(label: "dev.magicapple.MagicApple.volume",
                                      qos: .userInteractive)
    private let pending = Coalescer<(VolumeGesture, Double)>()

    /// Resolve output device + addresses once; returns nil if unsupported.
    func beginGesture() -> VolumeGesture? {
        guard let dev = Self.defaultDevice() else { return nil }
        var readA = AudioObjectPropertyAddress(
            mSelector: virtualMainVolume, mScope: outputScope,
            mElement: kAudioObjectPropertyElementMain)
        var write: [AudioObjectPropertyAddress]
        if AudioObjectHasProperty(dev, &readA) {
            write = [readA]
        } else {
            readA.mSelector = kAudioDevicePropertyVolumeScalar
            if AudioObjectHasProperty(dev, &readA) {
                write = [readA]
            } else {
                write = [1, 2].map {
                    AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                               mScope: outputScope, mElement: UInt32($0))
                }
                readA = write[0]
                guard AudioObjectHasProperty(dev, &readA) else { return nil }
            }
        }
        guard let v = Self.read(dev, &readA) else { return nil }
        let target = VolumeTarget(
            write: write, read: readA,
            mute: AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                             mScope: outputScope,
                                             mElement: kAudioObjectPropertyElementMain),
            device: dev)
        let g = VolumeGesture(target: target, startVolume: v)
        queue.async { [weak self] in self?.unmuteLocked(target) }
        return g
    }

    func endGesture() {}

    /// Latest-wins coalesced set; never queues more than one outstanding write.
    /// The resolved target travels with the value, so the final value can't be
    /// dropped by endGesture.
    func setVolume(_ g: VolumeGesture, _ v: Double) {
        pending.put((g, min(max(v, 0), 1)))
        queue.async { self.drain() }
    }

    /// Synchronous read on the calling thread (selftest only).
    func readVolume(_ g: VolumeGesture) -> Double? {
        var a = g.target.read
        return Self.read(g.target.device, &a)
    }

    private func drain() {
        while let (g, v) = pending.take() {
            let t = g.target
            for var a in t.write {
                var val = Float32(v)
                let t0 = CACurrentMediaTime()
                AudioObjectSetPropertyData(t.device, &a, 0, nil,
                                         UInt32(MemoryLayout<Float32>.size), &val)
                let d = CACurrentMediaTime() - t0
                g.setsPerformed += 1
                g.setDurationSum += d
                g.setDurationMax = max(g.setDurationMax, d)
            }
        }
    }

    private func unmuteLocked(_ t: VolumeTarget) {
        var m = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var a = t.mute
        guard AudioObjectHasProperty(t.device, &a),
              AudioObjectGetPropertyData(t.device, &a, 0, nil, &size, &m) == noErr, m != 0 else { return }
        m = 0
        AudioObjectSetPropertyData(t.device, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &m)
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
