import CoreAudio
import Foundation
import MagicCore
import QuartzCore

// kAudioHardwareServiceDeviceProperty_VirtualMainVolume ('vmvc'), absent from the CLT SDK headers.
private let virtualMainVolume: AudioObjectPropertySelector = 0x766D7663

/// Self-clocked media-key pacer for the volume slider. Posts at most one key
/// in flight, minimum 16 ms apart; the system applies the volume change and
/// draws its HUD, so audio and HUD can never disagree. Keeps pacing after the
/// gesture ends until `VolumePacer.nextKey` returns nil.
final class VolumeDriver {
    private static let tickInterval = 0.004
    private static let minSpacing = 0.016
    private static let landTimeout = 0.040

    struct Stats { var coarse = 0, fine = 0, jumps = 0, timeouts = 0, catchUpMs = 0.0 }
    static var lastT = 0.0
    static var finishedCount = 0
    static var totalJumps = 0
    static var totalTimeouts = 0
    /// Debug hook for --volume-bench: stats of the most recently finished gesture.
    static var lastStats = Stats()

    private let q = DispatchQueue(label: "dev.magicapple.MagicApple.volume", qos: .userInteractive)
    private let device: AudioDeviceID
    private var addr: AudioObjectPropertyAddress
    private var timer: DispatchSourceTimer?

    private var target: Double
    private(set) var currentTarget: Double
    private var inFlight = false
    private var inFlightJump = false
    private var vAtPost = 0.0
    private var postedAt = 0.0
    private var lastKeyAt = 0.0
    private var lastChangeAt = CACurrentMediaTime()
    private var gestureActive = true
    private var onIdle: (() -> Void)?
    private var keepAlive: VolumeDriver?
    private var stats = Stats()

    init?() {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var sysAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &sysAddr, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        device = id
        addr = AudioObjectPropertyAddress(
            mSelector: virtualMainVolume, mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain)
        if !AudioObjectHasProperty(device, &addr) {
            addr.mSelector = kAudioDevicePropertyVolumeScalar
        }
        guard AudioObjectHasProperty(device, &addr),
              let v = Self.read(device: id, addr: &addr) else { return nil }
        target = v
        currentTarget = v
        Self.lastT = v
    }

    func feed(_ t: Double) {
        let now = CACurrentMediaTime()
        q.async {
            self.target = t
            self.currentTarget = t
            Self.lastT = t
            self.lastChangeAt = now
            self.ensureTimer()
        }
    }

    /// Gesture ended with final target `t`; `onDone` fires once the pacer has
    /// caught up (nextKey == nil with nothing in flight).
    func end(_ t: Double, onDone: @escaping () -> Void) {
        let now = CACurrentMediaTime()
        q.async {
            self.gestureActive = false
            self.target = t
            self.currentTarget = t
            Self.lastT = t
            self.lastChangeAt = now
            self.onIdle = onDone
            self.keepAlive = self   // outlive the executor's dict until pacing catches up
            self.ensureTimer()
        }
    }

    private func ensureTimer() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now(), repeating: Self.tickInterval, leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    private func read() -> Double? {
        var a = addr
        return Self.read(device: device, addr: &a)
    }

    private static func read(device: AudioDeviceID, addr: inout AudioObjectPropertyAddress) -> Double? {
        var v = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &v) == noErr else { return nil }
        return Double(v)
    }

    private func write(_ v: Double) {
        var f = Float32(v)
        var a = addr
        AudioObjectSetPropertyData(device, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &f)
    }

    private func tick() {
        let now = CACurrentMediaTime()
        guard let v = read() else { return }
        if inFlight {
            if inFlightJump ? abs(v - vAtPost) > 0.005 : v != vAtPost {
                inFlight = false
            } else if now - postedAt > Self.landTimeout {
                inFlight = false
                stats.timeouts += 1
                Self.totalTimeouts += 1
            } else {
                return
            }
        }
        if now - lastKeyAt < Self.minSpacing { return }
        guard let move = VolumePacer.nextMove(target: target, current: v) else {
            if !gestureActive {
                stats.catchUpMs = (now - lastChangeAt) * 1000
                Self.lastStats = stats
                Self.finishedCount += 1
                stopTimer()
                onIdle?()
                onIdle = nil
                keepAlive = nil
            }
            return
        }
        switch move {
        case .key(.coarseUp): KeySynth.volumeStep(up: true, fine: false); stats.coarse += 1
        case .key(.coarseDown): KeySynth.volumeStep(up: false, fine: false); stats.coarse += 1
        case .key(.fineUp): KeySynth.volumeStep(up: true, fine: true); stats.fine += 1
        case .key(.fineDown): KeySynth.volumeStep(up: false, fine: true); stats.fine += 1
        case .jump(let preset, let up):
            write(preset)
            KeySynth.volumeStep(up: up, fine: false)
            stats.jumps += 1
            Self.totalJumps += 1
            inFlightJump = true
            vAtPost = preset
            inFlight = true
            postedAt = now
            lastKeyAt = now
            return
        }
        inFlightJump = false
        inFlight = true
        vAtPost = v
        postedAt = now
        lastKeyAt = now
    }
}
