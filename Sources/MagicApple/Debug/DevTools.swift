#if DEBUG
import AppKit
import MagicCore
import PrivateBridge
import os

/// Bench/selftest entry points invoked by launch flags (--volume-selftest,
/// --volume-bench). Debug builds only — release builds exclude this file.
extension AppDelegate {
    // MARK: - volume selftest

    func runVolumeSelftest() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            guard let before = VolumeController.currentVolume() else {
                self.logger.notice("volume selftest: cannot read volume")
                return
            }
            self.logger.notice("volume selftest: before=\(before, format: .fixed(precision: 3))")
            for _ in 0..<4 { KeySynth.volumeStep(up: true) }
            self.logger.notice("volume selftest: posted 4 up steps")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                for _ in 0..<4 { KeySynth.volumeStep(up: false) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    let after = VolumeController.currentVolume()
                    self.logger.notice("volume selftest: after=\(after ?? -1, format: .fixed(precision: 3))")
                }
            }
        }
    }

    // MARK: - volume bench

    /// Drives ActionExecutor with synthetic edge-slide events and measures how
    /// well the paced media keys track the target T. `--volume-bench` only.
    func runVolumeBench() {
        guard let executor else { return }
        let trig = Trigger.edgeSlide(edge: .left, fingers: 1)
        let geo = DeviceGeometry(widthMM: 127, heightMM: 77)
        let orig = VolumeController.currentVolume() ?? 0.5
        let start = min(max(orig, 0.30), 0.55)
        if abs(start - orig) > 1e-4 { VolumeController.setImmediate(start) }
        KeySynth.mediaKeysPosted = 0

        var readings: [(Double, Double, Double)] = []
        var target = start
        var sampling = true
        let lock = NSLock()
        DispatchQueue.global(qos: .userInteractive).async {
            while true {
                lock.lock(); let run = sampling; lock.unlock()
                if !run { return }
                if let v = VolumeController.currentVolume() {
                    let t = CACurrentMediaTime()
                    lock.lock(); readings.append((t, v, VolumeDriver.lastT)); lock.unlock()
                }
                usleep(2000)
            }
        }

        func send(_ events: [GestureEvent]) {
            executor.handle(deviceKey: "bench", geometry: geo, events: events, mtOffset: 0)
        }

        /// One leg: `totalMM` over `steps` samples spaced `interval` s.
        /// Returns metrics via `report`.
        func leg(at t0: Double, label: String, totalMM: Double, steps: Int,
                 interval: Double, report: @escaping (String) -> Void, next: @escaping () -> Void) {
            let dir = totalMM > 0 ? 1.0 : -1.0
            send([.continuousBegan(trig)])
            let beganAt = CACurrentMediaTime()
            let legStartT = VolumeDriver.lastT
            lock.lock(); let mark = readings.count; lock.unlock()
            var keysBefore = 0, timeoutsBefore = 0, jumpsBefore = 0
            keysBefore = KeySynth.mediaKeysPosted
            timeoutsBefore = VolumeDriver.totalTimeouts
            jumpsBefore = VolumeDriver.totalReversals
            let finishedBefore = VolumeDriver.finishedCount
            for i in 1...steps {
                let d = totalMM / Double(steps)
                DispatchQueue.main.asyncAfter(deadline: .now() + t0 + interval * Double(i)) {
                    target = VolumeMath.apply(current: target, deltaYMM: d, heightMM: geo.heightMM)
                    send([.continuousChanged(trig, ContinuousSample(deltaMM: [0, d], minX: 0, maxX: 0, timestamp: CACurrentMediaTime()))])
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + t0 + interval * Double(steps)) {
                send([.continuousEnded(trig)])
                let endAt = CACurrentMediaTime()
                // wait until the driver goes idle (max 3 s)
                var n = 0
                Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { timer in
                    n += 1
                    let now = CACurrentMediaTime()
                    let settled = VolumeDriver.finishedCount > finishedBefore
                    if settled || n > 150 || now - endAt > 3 {
                        timer.invalidate()
                        lock.lock()
                        let seg = Array(readings[mark...])
                        var changes = 0
                        var backwards = 0
                        var maxErr = 0.0
                        var lastV = seg.first?.1 ?? start
                        var lastChangeT = beganAt
                        for (t, v, drvT) in seg where t <= now {
                            if abs(v - lastV) > 0.005 {
                                changes += 1
                                if (v - lastV) * dir < 0 { backwards += 1 }
                                lastChangeT = t
                                lastV = v
                            }
                            maxErr = max(maxErr, abs(v - drvT))
                        }
                        lock.unlock()
                        let dur = min(endAt, lastChangeT) - beganAt
                        let rate = dur > 0 ? Double(changes) / dur : 0
                        let catchUp = max(0, lastChangeT - endAt) * 1000
                        var dump = ""
                        var pv = start
                        for (t, v, _) in seg where t <= now && abs(v - pv) > 0.001 {
                            dump += String(format: " %.3f@%.0f", v, (t - beganAt) * 1000)
                            pv = v
                        }
                        try? (dump + "\n").write(toFile: "/tmp/vtrace-\(label).txt", atomically: true, encoding: .utf8)
                        let r = String(format: "%@: updates=%.0f/s maxErr=%.3f catchUp=%.0fms keys=%d reversals=%d timeouts=%d backwards=%d dT=%.3f dV=%.3f",
                                       label, rate, maxErr, catchUp,
                                       KeySynth.mediaKeysPosted - keysBefore,
                                       VolumeDriver.totalReversals - jumpsBefore,
                                       VolumeDriver.totalTimeouts - timeoutsBefore, backwards,
                                       VolumeDriver.lastT - legStartT, lastV - (seg.first?.1 ?? start))
                        report(r)
                        next()
                    }
                }
            }
        }

        logger.notice("volume bench: start=\(start, format: .fixed(precision: 3))")
        // steady: 0.4 of range (30.8 mm) over 1.0 s @8 ms, then back
        leg(at: 1.0, label: "steady-up", totalMM: 30.8, steps: 125, interval: 0.008,
            report: { [self] r in logger.notice("bench \(r, privacy: .public)") }) { [self] in
            leg(at: 0.4, label: "steady-down", totalMM: -30.8, steps: 125, interval: 0.008,
                report: { [self] r in logger.notice("bench \(r, privacy: .public)") }) { [self] in
                // fast: 0.4 of range over 150 ms @8 ms, then back
                leg(at: 0.4, label: "fast-up", totalMM: 30.8, steps: 18, interval: 0.008,
                    report: { [self] r in logger.notice("bench \(r, privacy: .public)") }) { [self] in
                    leg(at: 0.4, label: "fast-down", totalMM: -30.8, steps: 18, interval: 0.008,
                        report: { [self] r in logger.notice("bench \(r, privacy: .public)") }) { [self] in
                        leg(at: 0.4, label: "flick", totalMM: 30.8, steps: 12, interval: 0.008,
                            report: { [self] r in logger.notice("bench \(r, privacy: .public)") }) { [self] in
                            leg(at: 0.4, label: "slow", totalMM: -30.8, steps: 100, interval: 0.02,
                                report: { [self] r in logger.notice("bench \(r, privacy: .public)") }) { [self] in
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
                                    if abs(start - orig) > 1e-4 { VolumeController.setImmediate(orig) }
                                    lock.lock(); sampling = false; lock.unlock()
                                    logger.notice("volume bench: done, restored to \(orig, format: .fixed(precision: 3)) keys total=\(KeySynth.mediaKeysPosted)")
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    func targetStr(_ t: Double) -> String { String(format: "%.3f", t) }
    // MARK: - glow demo

    /// `--touchbar-glow-demo`: feeds synthetic temps through the real
    /// applyTemps path at 1 Hz so heat-glow levels/trends can be screenshotted
    /// without a hot machine. Prints levels/trends to stdout each tick.
    func runGlowDemo() {
        guard let tb = touchBar else {
            logger.warning("glow demo: touch bar unavailable")
            return
        }
        tb.demoOverride = true
        tb.updateTempsTimer()
        var k = 0
        Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            var r = PBTemps()
            r.valid = 7
            r.gpu = 72
            r.cpu = Self.glowDemoCPU(k)
            r.battery = k <= 8 ? Float(34) + 0.5 * Float(k) : 38
            tb.applyTemps(r)
            FileHandle.standardOutput.write(
                "glow-demo t=\(k) \(tb.glowDebugSummary)\n".data(using: .utf8)!)
            k += 1
        }
    }

    /// `--airpods-selftest`: on the target AirPods, writes each listening
    /// mode, reads it back, then restores the original. Short — the user
    /// may be wearing them.
    func runAirPodsSelftest() {
        guard let airPods, let tid = airPods.targetDeviceID,
              let d = airPods.deviceList.first(where: { $0.id == tid }) else {
            logger.notice("airpods selftest: no capable device")
            FileHandle.standardOutput.write("airpods selftest: no capable device\n".data(using: .utf8)!)
            return
        }
        let orig = d.mode ?? .off
        logger.notice("airpods selftest: '\(d.name, privacy: .public)' productID=0x\(String(d.productID, radix: 16), privacy: .public) original=\(orig.touchBarCap, privacy: .public)")
        FileHandle.standardOutput.write(
            "airpods selftest: '\(d.name)' pid=0x\(String(d.productID, radix: 16)) original=\(orig)\n"
                .data(using: .utf8)!)
        let modes: [ListeningMode] = [.off, .noiseCancellation, .transparency, .adaptive]
        var step = 0
        Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] timer in
            guard let self, let airPods = self.airPods else { timer.invalidate(); return }
            if step < modes.count {
                let m = modes[step]
                airPods.set(m, on: tid)
                step += 1
            } else {
                timer.invalidate()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    let readback = airPods.deviceList.first(where: { $0.id == tid })?.mode
                    let supported = airPods.deviceList.first(where: { $0.id == tid })?.supported ?? []
                    let line = "airpods selftest: final=\(readback?.touchBarCap ?? "?") "
                        + "supported=\(supported.map(\.touchBarCap).joined(separator: ",")) — restoring \(orig)"
                    self.logger.notice("\(line, privacy: .public)")
                    FileHandle.standardOutput.write((line + "\n").data(using: .utf8)!)
                    airPods.set(orig, on: tid)
                }
            }
        }
    }

    /// `--charge-demo`: synthetic power samples through the real
    /// ChargeService pipeline (inject pauses real SMC ticks): 45 s of a
    /// fallen-back 5 V contract, 50 s healthy after replug, then a 70 W
    /// load on a 60 W adapter — compressed 5× so each UI state is visible
    /// for several seconds of wall time. Snapshot lines print via the
    /// onUpdate hook in AppDelegate.
    func runChargeDemo() {
        guard charge != nil else {
            FileHandle.standardOutput.write("charge demo: no charge service\n".data(using: .utf8)!)
            return
        }
        var k = 0  // wall tick: 1 s → synthetic +5 s
        Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            guard let charge = self?.charge else { timer.invalidate(); return }
            let t = Double(k) * 5
            k += 1
            let s: ChargeSample
            switch t {
            case ..<50:  // contract stuck at ~5 V
                s = ChargeSample(t: t, onAC: true, adapterW: 60, adapterV: 20,
                                 inV: 4.66, inW: 13.6, systemW: 25.6)
            case ..<105: // healthy after replug (battery charging ~26 W)
                s = ChargeSample(t: t, onAC: true, adapterW: 60, adapterV: 20,
                                 inV: 19.7, inW: 54.6, systemW: 28.8)
            case ..<185: // system pulls 70 W from a 60 W adapter
                s = ChargeSample(t: t, onAC: true, adapterW: 60, adapterV: 20,
                                 inV: 19.7, inW: 56, systemW: 70)
            default:
                timer.invalidate()
                charge.endDemo()
                FileHandle.standardOutput.write("charge demo: done\n".data(using: .utf8)!)
                return
            }
            charge.inject(s)
        }
    }

    /// `--memory-demo`: synthetic samples through the real MemoryService
    /// (throwaway learner dir — the real history is untouched):
    /// (a) Docker pressure → "đóng bớt app" alert; (b) fseventsd 25 GB →
    /// "khởi động lại" alert; (c) simulated restart → learner records a
    /// true positive; (d) opens the detail window. Prints each line.
    func runMemoryDemo() {
        guard let memory else {
            FileHandle.standardOutput.write("memory demo: no service\n".data(using: .utf8)!)
            return
        }
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("memory-demo-\(UUID().uuidString)")
        memory.enableDemo(tmp)
        let t0 = Date().timeIntervalSince1970 - 3 * 86400   // uptime ~3 days
        func proc(_ pid: Int32, _ name: String, _ mem: Double,
                  _ cmprs: Double, _ uid: Int32) -> ProcSample {
            ProcSample(pid: pid, name: name, memMB: mem, cmprsMB: cmprs, uid: uid)
        }
        var k = 0  // 1 wall second → 10 synthetic minutes
        Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            guard let self, let memory = self.memory else { timer.invalidate(); return }
            let t = t0 + 3 * 86400 + Double(k) * 600
            k += 1
            switch k {
            case ...5:   // (a) heavy workload: Docker VM + real pressure
                memory.inject(MemorySample(
                    t: t, bootTime: t0, swapUsedMB: 3130, pressureLevel: 4,
                    procs: [
                        proc(101, "com.apple.Virtua", 15259, 8554, 502),
                        proc(1, "fseventsd", 300, 120, 1),
                        proc(2, "Safari", 2500, 400, 502),
                    ]))
            case 6...7:  // healthy gap → cleared
                memory.inject(MemorySample(
                    t: t, bootTime: t0, swapUsedMB: 800, pressureLevel: 1,
                    procs: [proc(1, "fseventsd", 300, 120, 1),
                            proc(2, "Safari", 2500, 400, 502)]))
            case 8...10: // (b) the real incident: fseventsd ~25 GB
                memory.inject(MemorySample(
                    t: t, bootTime: t0, swapUsedMB: 23000, pressureLevel: 2,
                    procs: [
                        proc(1, "fseventsd", 25000, 22000, 1),
                        proc(3, "WiFiAgent", 2000, 300, 1),
                        proc(4, "loginwindow", 1000, 500, 1),
                        proc(2, "Safari", 2500, 400, 502),
                    ]))
            case 11:
                // (c) simulated restart: pre → post
                let pre = MemorySample(
                    t: t - 300, bootTime: t0, swapUsedMB: 23000, pressureLevel: 2,
                    procs: [proc(1, "fseventsd", 25000, 22000, 1),
                            proc(2, "Safari", 2500, 400, 502)])
                let post = MemorySample(
                    t: t, bootTime: t, swapUsedMB: 150, pressureLevel: 1,
                    procs: [proc(1, "fseventsd", 40, 5, 1),
                            proc(2, "Safari", 800, 100, 502)])
                memory.recordDemoRestart(pre: pre, post: post,
                                         alertActive: true, predicted: 25000)
                FileHandle.standardOutput.write(
                    "memory-demo: restart recorded (TP)\n".data(using: .utf8)!)
            case 13:     // (d) open the detail window
                self.showMemory()
            case 16:
                timer.invalidate()
                FileHandle.standardOutput.write("memory demo: done\n".data(using: .utf8)!)
            default:
                break
            }
        }
    }

    /// `--temps-trace`: prints the live glow levels/trends (fed by the real
    /// 1 s sensor path) to stdout each second, for flap/CPU measurement.
    func runTempsTrace() {
        var k = 0
        Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let tb = self?.touchBar else { return }
            FileHandle.standardOutput.write(
                "temps-trace t=\(k) \(tb.glowDebugSummary)\n".data(using: .utf8)!)
            k += 1
        }
    }

    /// CPU schedule: 70→92 at +1/s (t≤22), hold 94 for 12 s (t≤35),
    /// ramp to 102 at +2/s (t≤39), hold 12 s (t≤52), fall −1/s to 85, hold.
    static func glowDemoCPU(_ k: Int) -> Float {
        switch k {
        case ...22: return Float(70 + k)
        case ...35: return 94
        case ...39: return Float(94 + 2 * (k - 35))
        case ...52: return 102
        case ...69: return Float(102 - (k - 52))
        default: return 85
        }
    }
}
extension AppDelegate {
    /// `--multitouch-restart-stress`: hammers MultitouchService.restart()
    /// ~300 times with 20–200 ms random spacing on main — the path a wake
    /// + hot-plug burst takes. Prints "stress ok" and exits 0 on success.
    func runMultitouchRestartStress() {
        guard let mt else {
            FileHandle.standardOutput.write("stress: no mt service\n".data(using: .utf8)!)
            exit(1)
        }
        var n = 0
        func step() {
            mt.restart()
            n += 1
            if n >= 300 {
                FileHandle.standardOutput.write("stress ok\n".data(using: .utf8)!)
                exit(0)
            }
            DispatchQueue.main.asyncAfter(
                deadline: .now() + .milliseconds(Int.random(in: 20...200))) { step() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { step() }
    }
}
#endif
