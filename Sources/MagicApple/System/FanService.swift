import Foundation
import MagicCore
import PrivateBridge
import os

/// Drives FanController and talks to the privileged helper over XPC.
/// 1 s timer runs only while the mode isn't .apple and the helper is reachable.
final class FanService {
    var mode: FanMode = .apple { didSet { updateTimer() } }
    private(set) var reachable = false
    private(set) var helperVersion: String?
    var onConflict: () -> Void = {}
    var debugEnabled = false

    private var conn: NSXPCConnection?
    private var retryTimer: DispatchSourceTimer?
    private var controller = FanController(mode: .apple,
                                           limits: FanLimits(minRPM: 1200, maxRPM: 7200))
    private var limitsKnown = false
    private var timer: DispatchSourceTimer?
    private var appleTarget: Double?
    private var lastCmd: FanCommand?
    private var lastSentRPM = 0.0
    private var lastSendAt = Date.distantPast
    private var conflictTicks = 0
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
        let want = mode != .apple && !reachable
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
        let want = mode != .apple && reachable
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
            if mode == .apple { sendAuto() }
        }
        controller.mode = mode
    }

    func suspendForSleep() { sendAuto() }
    func resumeFromWake() { updateTimer() }

    /// Best-effort synchronous auto before exit.
    func shutdown() {
        let sem = DispatchSemaphore(value: 0)
        remote()?.setAuto { _, _ in sem.signal() }
        _ = sem.wait(timeout: .now() + 0.5)
    }

    private func sendAuto() {
        remote()?.setAuto { _, _ in }
    }

    private func tick() {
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
        var inputs = FanInputs(
            cpuMax: t.valid & 1 != 0 ? Double(t.cpu) : nil,
            gpuMax: t.valid & 2 != 0 ? Double(t.gpu) : nil,
            battery: t.valid & 4 != 0 ? Double(t.battery) : nil,
            now: Date().timeIntervalSince1970,
            appleTargetRPM: appleTarget)
        let cmd = controller.step(inputs)

        // send when the command changes, or every 2 s as a heartbeat
        if cmd != lastCmd || Date().timeIntervalSince(lastSendAt) > 2 {
            switch cmd {
            case .auto:
                remote()?.setAuto { _, _ in }
                lastSentRPM = 0
            case .manual(let rpm):
                remote()?.setTarget(rpm: rpm) { ok, err in
                    if !ok {
                        self.q.async { self.conflictTicks += 1 }
                        self.logger.warning("setTarget failed: \(err ?? "?", privacy: .public)")
                    }
                }
                lastSentRPM = rpm
            }
            lastSendAt = Date()
            lastCmd = cmd
        }

        // conflict: we command manual but the SMC says auto / another target
        if case .manual = cmd, fan.valid & 16 != 0 {
            let foreign = fan.mode == 0 ||
                (fan.valid & 2 != 0 && abs(Double(fan.target) - lastSentRPM) > 200)
            conflictTicks = foreign ? conflictTicks + 1 : 0
            if conflictTicks >= 3 {
                conflictTicks = 0
                mode = .apple
                sendAuto()
                DispatchQueue.main.async { self.onConflict() }
            }
        } else {
            conflictTicks = 0
        }

        let chip = [t.valid & 1 != 0 ? Double(t.cpu) : nil,
                    t.valid & 2 != 0 ? Double(t.gpu) : nil].compactMap { $0 }.max() ?? 0
        lastStatus = String(format: "Quạt: %@ rpm · chip %.0f° · pin %.0f°",
                            fanRPMText(fan), chip,
                            t.valid & 4 != 0 ? Double(t.battery) : 0)
        if debugEnabled {
            logger.notice("fan: mode=\(self.mode.rawValue, privacy: .public) chip=\(chip, format: .fixed(precision: 0), privacy: .public) chipEma=\(inputs.cpuMax ?? 0, format: .fixed(precision: 1), privacy: .public) bat=\(inputs.battery ?? 0, format: .fixed(precision: 0), privacy: .public) appleTg=\(self.appleTarget ?? -1, format: .fixed(precision: 0), privacy: .public) cmd=\(String(describing: cmd), privacy: .public) F0Ac=\(fan.actual, format: .fixed(precision: 0), privacy: .public) F0Tg=\(fan.target, format: .fixed(precision: 0), privacy: .public) F0Md=\(fan.mode, privacy: .public)")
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
