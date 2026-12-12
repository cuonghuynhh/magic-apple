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

    struct Stats { var coarse = 0, fine = 0, reversals = 0, timeouts = 0, catchUpMs = 0.0 }
    #if DEBUG
    static var lastT = 0.0
    static var finishedCount = 0
    static var totalReversals = 0
    static var totalTimeouts = 0
    #endif
    /// Debug hook for --volume-bench: stats of the most recently finished gesture.
    static var lastStats = Stats()

    private let q = DispatchQueue(label: "dev.magicapple.MagicApple.volume", qos: .userInteractive)
    private let device: AudioDeviceID
    private var addr: AudioObjectPropertyAddress
    private var timer: DispatchSourceTimer?

    private var target: Double
    private(set) var currentTarget: Double
    private var inFlight = false
    private var vAtPost = 0.0
    private var postedAt = 0.0
    private var lastKeyAt = 0.0
    private var lastChangeAt = CACurrentMediaTime()
    private var gestureActive = true
    private var onIdle: (() -> Void)?
    private var keepAlive: VolumeDriver?
    private var guards = VolumeGuards()
    private var lastV = 0.0
    private var lastVDir = 0
    private var stats = Stats()
    private let tracing: Bool
    private var traceRows = ["t_ms,finger_dy_mm,T,V,key,event"]
    private var traceT0 = 0.0

    init?(tracing: Bool = false) {
        self.tracing = tracing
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
        #if DEBUG
        Self.lastT = v
        #endif
        traceT0 = CACurrentMediaTime()
    }

    private func trace(_ dy: String = "", _ t: Double? = nil, _ v: Double? = nil,
                       _ key: String = "", _ event: String = "") {
        guard tracing else { return }
        let ms = (CACurrentMediaTime() - traceT0) * 1000
        traceRows.append("\(ms),\(dy),\(t.map { String($0) } ?? ""),\(v.map { String($0) } ?? ""),\(key),\(event)")
    }

    private func flushTrace() {
        guard tracing else { return }
        let rows = traceRows
        DispatchQueue.global(qos: .utility).async {
            let dir = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Logs/MagicApple")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let name = "vol-trace-\(Int(Date().timeIntervalSince1970 * 1000)).csv"
            try? rows.joined(separator: "\n").write(to: dir.appendingPathComponent(name),
                                                    atomically: true, encoding: .utf8)
            if var files = try? FileManager.default.contentsOfDirectory(atPath: dir.path)
                .filter({ $0.hasPrefix("vol-trace-") }).sorted() {
                let fm = FileManager.default
                let cutoff = Date().addingTimeInterval(-3 * 86400)
                files = files.filter { f in
                    let p = dir.appendingPathComponent(f)
                    let old = ((try? fm.attributesOfItem(atPath: p.path)[.modificationDate]) as? Date)
                        .map { $0 < cutoff } ?? false
                    if old { try? fm.removeItem(at: p) }
                    return !old
                }
                for f in files.dropLast(20) {
                    try? fm.removeItem(at: dir.appendingPathComponent(f))
                }
            }
        }
    }

    func feed(_ t: Double, deltaY: Double) {
        let now = CACurrentMediaTime()
        q.async {
            self.target = t
            self.currentTarget = t
            #if DEBUG
            Self.lastT = t
            #endif
            self.lastChangeAt = now
            self.guards.feed(deltaY: deltaY)
            self.trace(deltaY == 0 ? "" : String(format: "%.3f", deltaY), t)
            self.ensureTimer()
        }
    }

    /// Gesture ended with final target `t`; `onDone` fires once the pacer has
    /// caught up (nextKey == nil with nothing in flight).
    func end(_ t: Double, onDone: @escaping () -> Void) {
        let now = CACurrentMediaTime()
        q.async {
            self.gestureActive = false
            self.guards.end(at: now)
            self.target = t
            self.currentTarget = t
            #if DEBUG
            Self.lastT = t
            #endif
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

    private func tick() {
        let now = CACurrentMediaTime()
        guard let v = read() else { return }
        let dv = v - lastV
        var ev = ""
        if abs(dv) >= 0.005 {
            let dir = dv > 0 ? 1 : -1
            if lastVDir != 0 && dir != lastVDir {
                stats.reversals += 1
                #if DEBUG
                Self.totalReversals += 1
                #endif
            }
            lastVDir = dir
            lastV = v
        }
        if !gestureActive, now - lastChangeAt > VolumeGuards.catchUpCap {
            finish()
            return
        }
        if abs(dv) >= 0.005 || !ev.isEmpty {
            trace("", nil, v, "", ev)
        }
        if inFlight {
            if v != vAtPost {
                inFlight = false
                guards.noteLanded()
                ev = "landed"
            } else if now - postedAt > Self.landTimeout {
                inFlight = false
                stats.timeouts += 1
                #if DEBUG
                Self.totalTimeouts += 1
                #endif
                guards.noteTimeout()
                ev = "timeout"
            } else {
                return
            }
        }
        if now - lastKeyAt < Self.minSpacing { return }
        guard let key = VolumePacer.nextKey(target: target, current: v) else {
            if !gestureActive { finish() }
            return
        }
        guard guards.allowKey(key, d: target - v, at: now) else { return }
        let keyStr: String
        switch key {
        case .coarseUp: KeySynth.volumeStep(up: true, fine: false); stats.coarse += 1; keyStr = "c+"
        case .coarseDown: KeySynth.volumeStep(up: false, fine: false); stats.coarse += 1; keyStr = "c-"
        case .fineUp: KeySynth.volumeStep(up: true, fine: true); stats.fine += 1; keyStr = "f+"
        case .fineDown: KeySynth.volumeStep(up: false, fine: true); stats.fine += 1; keyStr = "f-"
        }
        trace("", nil, v, keyStr, "post")
        inFlight = true
        vAtPost = v
        postedAt = now
        lastKeyAt = now
    }

    private func finish() {
        stats.catchUpMs = (CACurrentMediaTime() - lastChangeAt) * 1000
        Self.lastStats = stats
        #if DEBUG
        Self.finishedCount += 1
        #endif
        stopTimer()
        flushTrace()
        onIdle?()
        onIdle = nil
        keepAlive = nil
    }
}
