import Foundation
import MagicCore
import PrivateBridge
import os

enum FanHold { case sleep, lid }

/// Drives FanController and talks to the privileged helper over XPC.
/// 1 s timer runs only while the mode isn't .apple and the helper is reachable.
final class FanService {
    /// The persisted user choice — never rewritten by the service itself.
    var mode: FanMode = .apple {
        didSet {
            // an explicit pick clears any conflict pause/stop
            suspended = false
            pausedUntil = nil
            conflictTimes.removeAll()
            conflictWarning = nil
            prevSentRPM = nil
            updateTimer()
        }
    }
    private(set) var reachable = false
    private(set) var helperVersion: String?
    /// Non-nil while a foreign controller is suspected: pause text or,
    /// after 3 conflicts in 10 min, the persistent stop text.
    private(set) var conflictWarning: String?
    var debugEnabled = false

    private var conn: NSXPCConnection?
    private var retryTimer: DispatchSourceTimer?
    private var controller = FanController(mode: .apple,
                                           limits: FanLimits(minRPM: 1200, maxRPM: 7200))
    private var limitsKnown = false
    private var timer: DispatchSourceTimer?
    private var appleTarget: Double?
    private var lastCmd: FanCommand?
    /// rpm sent on the *previous* tick; nil when the last command was .auto.
    private var prevSentRPM: Double?
    private var lastSendAt = Date.distantPast
    private var lastDebugLogAt = Date.distantPast
    private var lastDebugRPM: Double?
    private var lastDebugWasManual = false
    private var detector = FanConflictDetector()
    private var pausedUntil: Date?
    private var suspended = false
    private var conflictTimes: [Date] = []
    private var holds: Set<FanHold> = []
    private var lastStatus = ""
    private let q = DispatchQueue(label: "dev.magicapple.MagicApple.fan", qos: .utility)
    private let logger = Logger(subsystem: "dev.magicapple.MagicApple", category: "fan")

    var helperInstalled: Bool {
        FileManager.default.fileExists(atPath: "/Library/PrivilegedHelperTools/dev.magicapple.fanhelper")
    }

    var statusLine: String { lastStatus }

    func start() { connect() }

    /// Connects (or reconnects) to the helper. Safe to call repeatedly —
    /// each attempt creates a fresh NSXPCConnection.
    func connect() {
        q.async { [self] in
            conn?.invalidate()
            let c = NSXPCConnection(machServiceName: fanHelperMachService)
            c.remoteObjectInterface = NSXPCInterface(with: FanHelperProtocol.self)
            c.invalidationHandler = { [weak self] in
                self?.q.async {
                    if self?.reachable == true {
                        self?.logger.notice("fan helper: unreachable (invalidated)")
                    }
                    self?.reachable = false
                    self?.updateTimer()
                }
            }
            c.interruptionHandler = { [weak self] in
                self?.q.async {
                    if self?.reachable == true {
                        self?.logger.notice("fan helper: unreachable (interrupted)")
                    }
                    self?.reachable = false
                    self?.updateTimer()
                }
            }
            c.resume()
            conn = c
            remote()?.version { [weak self] v in
                self?.q.async {
                    guard let self else { return }
                    if !self.reachable {
                        self.logger.notice("fan helper: connected v\(v, privacy: .public)")
                    }
                    self.reachable = true
                    self.helperVersion = v
                    self.updateTimer()
                }
            }
            updateRetry()
        }
    }

    private func updateRetry() {
        let want = mode != .apple && !reachable && !suspended && !held
        if want, retryTimer == nil {
            logger.notice("fan helper: retrying every 5s")
            let t = DispatchSource.makeTimerSource(queue: q)
            t.schedule(deadline: .now() + 5, repeating: 5)
            t.setEventHandler { [weak self] in self?.connect() }
            retryTimer = t
            t.resume()
        } else if !want, let t = retryTimer {
            retryTimer = nil
            t.cancel()
        }
    }

    private func remote() -> FanHelperProtocol? {
        conn?.remoteObjectProxyWithErrorHandler { [weak self] _ in
            self?.q.async { self?.reachable = false }
        } as? FanHelperProtocol
    }

    func updateTimer() {
        updateRetry()
        let want = mode != .apple && reachable && !suspended && !held
        if want, timer == nil {
            controller.mode = mode
            let t = DispatchSource.makeTimerSource(queue: q)
            t.schedule(deadline: .now(), repeating: 1.0, leeway: .milliseconds(100))
            t.setEventHandler { [weak self] in self?.tick() }
            timer = t
            t.resume()
        } else if !want, let t = timer {
            timer = nil
            t.cancel()
            if mode == .apple && !suspended && !held { sendAuto(reason: "mode apple") }
        }
        controller.mode = mode
    }

    /// A hold stops the 1 s timer and forces Apple auto without touching
    /// `mode`; releasing the last hold restarts control from scratch.
    func setHold(_ h: FanHold, _ on: Bool, waitForAck: Bool = false) {
        var entered = false
        q.sync {
            if on {
                if holds.isEmpty {
                    entered = true
                    timer?.cancel()
                    timer = nil
                    lastCmd = nil
                    prevSentRPM = nil
                    detector = FanConflictDetector()
                    limitsKnown = false
                    appleTarget = nil
                    lastDebugLogAt = .distantPast
                    lastDebugRPM = nil
                    lastDebugWasManual = false
                    lastStatus = h == .lid
                        ? "Quạt: Apple tự động (gập máy)"
                        : "Quạt: Apple tự động (ngủ)"
                    sendAuto(reason: h == .lid ? "lid closed" : "sleep")
                }
                holds.insert(h)
            } else if holds.contains(h) {
                holds.remove(h)
                if holds.isEmpty {
                    updateTimer()
                    logger.notice("fan: resumed (reason: \(h == .sleep ? "wake" : "lid open", privacy: .public))")
                }
            }
            updateRetry()
        }
        if entered, waitForAck {
            let sem = DispatchSemaphore(value: 0)
            remote()?.setAuto { _, _ in sem.signal() }
            _ = sem.wait(timeout: .now() + 0.5)
        }
    }

    func suspendForSleep() { setHold(.sleep, true, waitForAck: true) }
    func resumeFromWake() { setHold(.sleep, false) }

    /// Best-effort synchronous auto before exit.
    func shutdown() {
        sendAuto(reason: "quit")
        let sem = DispatchSemaphore(value: 0)
        remote()?.setAuto { _, _ in sem.signal() }
        _ = sem.wait(timeout: .now() + 0.5)
    }

    /// Auto for a non-curve reason (conflict, sleep, quit, user picked Apple).
    /// Logs the transition — curve-driven transitions are logged in tick().
    private func sendAuto(reason: String) {
        remote()?.setAuto { _, _ in }
        logger.notice("fan: auto (reason: \(reason, privacy: .public))")
    }

    /// Three consecutive foreign readbacks: someone else is writing the fan.
    /// Send auto and pause 60 s (does NOT touch the persisted mode); three
    /// conflicts within 10 min stop control until the user re-picks a mode.
    private func handleConflict(fan: PBFanStats, prevSent: Double) {
        prevSentRPM = nil
        lastCmd = nil
        let detail: String
        if fan.valid & 16 != 0 && fan.mode == 0 {
            detail = "F0Md=0 ×3"
        } else {
            detail = String(format: "F0Tg=%.0f vs sent %.0f ×3",
                            fan.valid & 2 != 0 ? Double(fan.target) : -1, prevSent)
        }
        sendAuto(reason: "conflict: \(detail)")

        let now = Date()
        conflictTimes.append(now)
        conflictTimes = conflictTimes.filter { now.timeIntervalSince($0) < 600 }
        if conflictTimes.count >= 3 {
            suspended = true
            pausedUntil = nil
            conflictWarning = "Một app khác đang điều khiển quạt — đã tạm dừng; chọn lại chế độ trong menu Quạt"
            logger.notice("fan: stopped (3 conflicts in 10 min)")
            updateTimer()
        } else {
            pausedUntil = now.addingTimeInterval(60)
            conflictWarning = "Một app khác đang điều khiển quạt — tạm dừng 60 s"
            logger.notice("fan: paused 60s")
        }
    }

    private var held: Bool { !holds.isEmpty }

    private func tick() {
        guard !held else { return }
        let now = Date()
        if let until = pausedUntil {
            if now < until {
                lastStatus = "Quạt: tạm dừng 60 s (xung đột)"
                return
            }
            pausedUntil = nil
            conflictWarning = nil
            logger.notice("fan: resumed")
        }
        let t = TempsProvider.shared.current()
        let fan = PBSensorsFan()
        if fan.valid & 16 != 0 && fan.mode == 0, fan.valid & 2 != 0 {
            appleTarget = Double(fan.target)
        }
        if limitsKnown == false, fan.valid & 12 == 12 {
            controller = FanController(mode: mode,
                                       limits: FanLimits(minRPM: Double(fan.minRPM),
                                                         maxRPM: Double(fan.maxRPM)))
            limitsKnown = true
        }

        // Conflict check on this readback — it reflects what we sent on the
        // PREVIOUS tick, so compare before computing/sending the new command.
        if let prev = prevSentRPM,
           detector.observe(readMode: fan.valid & 16 != 0 ? fan.mode : 1,
                            readTarget: fan.valid & 2 != 0 ? Double(fan.target) : nil,
                            prevSent: prev,
                            sentAgo: now.timeIntervalSince(lastSendAt),
                            now: now.timeIntervalSince1970) {
            handleConflict(fan: fan, prevSent: prev)
        }
        if suspended || pausedUntil != nil {
            let chip = [t.valid & 1 != 0 ? Double(t.cpu) : nil,
                        t.valid & 2 != 0 ? Double(t.gpu) : nil].compactMap { $0 }.max() ?? 0
            lastStatus = suspended
                ? "Quạt: tạm dừng (xung đột)"
                : String(format: "Quạt: tạm dừng 60 s (xung đột) · chip %.0f°", chip)
            return
        }

        let inputs = FanInputs(
            cpuMax: t.valid & 1 != 0 ? Double(t.cpu) : nil,
            gpuMax: t.valid & 2 != 0 ? Double(t.gpu) : nil,
            battery: t.valid & 4 != 0 ? Double(t.battery) : nil,
            now: now.timeIntervalSince1970,
            appleTargetRPM: appleTarget)
        let cmd = controller.step(inputs)

        // log only auto↔manual transitions — the curve nudges rpm most
        // ticks and a per-tick "manual (curve)" line would flood the log
        let manualNow = cmd != .auto
        if manualNow != (lastCmd.map { $0 != .auto } ?? !manualNow) {
            switch cmd {
            case .auto: logger.notice("fan: auto (reason: curve idle)")
            case .manual: logger.notice("fan: manual (curve)")
            }
        }
        if cmd != lastCmd || now.timeIntervalSince(lastSendAt) > 2 {
            switch cmd {
            case .auto:
                remote()?.setAuto { _, _ in }
                prevSentRPM = nil
            case .manual(let rpm):
                remote()?.setTarget(rpm: rpm) { ok, err in
                    if !ok {
                        self.logger.warning("setTarget failed: \(err ?? "?", privacy: .public)")
                    }
                }
                prevSentRPM = rpm
            }
            lastSendAt = now
            lastCmd = cmd
        }

        let chip = [t.valid & 1 != 0 ? Double(t.cpu) : nil,
                    t.valid & 2 != 0 ? Double(t.gpu) : nil].compactMap { $0 }.max() ?? 0
        lastStatus = String(format: "Quạt: %@ rpm · chip %.0f° · pin %.0f°",
                            fanRPMText(fan), chip,
                            t.valid & 4 != 0 ? Double(t.battery) : 0)
        if debugEnabled {
            // persisted (bug reports) but throttled: on auto↔manual change,
            // on ≥200 rpm drift since the last logged line, else every 30 s
            let rpm: Double?
            let manual: Bool
            switch cmd {
            case .auto: rpm = nil; manual = false
            case .manual(let r): rpm = r; manual = true
            }
            let changed = manual != lastDebugWasManual
            let drifted = rpm.map { r in lastDebugRPM.map { abs(r - $0) >= 200 } ?? true } ?? false
            if changed || drifted || now.timeIntervalSince(lastDebugLogAt) >= 30 {
                logger.notice("fan: mode=\(self.mode.rawValue, privacy: .public) chip=\(chip, format: .fixed(precision: 0), privacy: .public) chipEma=\(inputs.cpuMax ?? 0, format: .fixed(precision: 1), privacy: .public) bat=\(inputs.battery ?? 0, format: .fixed(precision: 0), privacy: .public) appleTg=\(self.appleTarget ?? -1, format: .fixed(precision: 0), privacy: .public) cmd=\(String(describing: cmd), privacy: .public) F0Ac=\(fan.actual, format: .fixed(precision: 0), privacy: .public) F0Tg=\(fan.target, format: .fixed(precision: 0), privacy: .public) F0Md=\(fan.mode, privacy: .public)")
                lastDebugLogAt = now
                lastDebugRPM = rpm
                lastDebugWasManual = manual
            }
        }
    }

    private func fanRPMText(_ fan: PBFanStats) -> String {
        guard fan.valid & 1 != 0 else { return "—" }
        let r = Int(fan.actual.rounded())
        var s = String(r), out = ""
        while s.count > 3 {
            out = "." + s.suffix(3) + out
            s = String(s.dropLast(3))
        }
        return s + out
    }
}
