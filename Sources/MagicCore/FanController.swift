import Foundation

public enum FanMode: String, Codable, CaseIterable {
    case apple, quiet, balanced, cool
}

public struct FanInputs {
    public var cpuMax: Double?
    public var gpuMax: Double?
    public var battery: Double?
    public var now: Double
    /// Last F0Tg observed while the SMC was in auto mode.
    public var appleTargetRPM: Double?

    public init(cpuMax: Double? = nil, gpuMax: Double? = nil, battery: Double? = nil,
                now: Double, appleTargetRPM: Double? = nil) {
        self.cpuMax = cpuMax
        self.gpuMax = gpuMax
        self.battery = battery
        self.now = now
        self.appleTargetRPM = appleTargetRPM
    }
}

public struct FanLimits {
    public var minRPM: Double
    public var maxRPM: Double
    public init(minRPM: Double, maxRPM: Double) {
        self.minRPM = minRPM
        self.maxRPM = maxRPM
    }
}

public enum FanCommand: Equatable {
    case auto
    case manual(rpm: Double)
}

/// Closed-loop fan policy: smoothed chip temperature and raw battery
/// temperature drive piecewise curves; the larger of them (or Apple's last
/// auto target) wins. Anti-pumping: 500/200 rpm per second ramp limits,
/// +4 °C hysteresis on decreases, and a 20 s hold after any increase.
/// Chip ≥ 100 °C jumps to 100% immediately.
public struct FanController {
    public var mode: FanMode
    private let limits: FanLimits

    private var chipEma: Double?
    private var lastT: Double?
    private var currentRPM: Double?
    private var lastIncreaseT: Double?

    public init(mode: FanMode, limits: FanLimits) {
        self.mode = mode
        self.limits = limits
    }

    private var chipShift: Double {
        switch mode { case .quiet: return 10; case .cool: return -10; default: return 0 }
    }
    private var batteryShift: Double { mode == .cool ? -2 : 0 }

    private func chipCurve(_ t: Double) -> Double {
        // percent of the min..max range, piecewise linear, flat outside
        let s = chipShift
        let pts: [(Double, Double)] = [(65 + s, 0.30), (75 + s, 0.45),
                                       (85 + s, 0.75), (90 + s, 1.0)]
        if t < pts[0].0 { return 0 }
        if t >= pts[3].0 { return rpm(1.0) }
        for i in 0..<3 where t < pts[i + 1].0 {
            let (t0, p0) = pts[i], (t1, p1) = pts[i + 1]
            return rpm(p0 + (p1 - p0) * (t - t0) / (t1 - t0))
        }
        return 0
    }

    private func batteryCurve(_ t: Double) -> Double {
        let s = batteryShift
        switch t {
        case ..<(36 + s): return 0
        case ..<(38 + s): return rpm(0.40)
        case ..<(40 + s): return rpm(0.60)
        case ..<(42 + s): return rpm(0.80)
        default: return rpm(1.0)
        }
    }

    private func rpm(_ p: Double) -> Double {
        limits.minRPM + p * (limits.maxRPM - limits.minRPM)
    }

    public mutating func step(_ i: FanInputs) -> FanCommand {
        guard mode != .apple else { return .auto }

        let dt = lastT.map { max(i.now - $0, 0) } ?? 0
        lastT = i.now

        let raw = max(i.cpuMax ?? -.infinity, i.gpuMax ?? -.infinity)
        if raw > -.infinity {
            if let ema = chipEma {
                chipEma = ema + (1 - exp(-dt / 5.0)) * (raw - ema)
            } else {
                chipEma = raw
            }
        }

        // emergency: unsmoothed chip ≥ 100 °C
        if raw >= 100 {
            currentRPM = limits.maxRPM
            lastIncreaseT = i.now
            return .manual(rpm: limits.maxRPM)
        }

        var desired = max(chipCurve(chipEma ?? -.infinity),
                          batteryCurve(i.battery ?? -.infinity))
        if let apple = i.appleTargetRPM { desired = max(desired, apple) }

        if desired <= 0 {
            // back to auto only after hysteresis says all curves are off
            // and the post-increase hold has elapsed
            let hysteretic = max(chipCurve((chipEma ?? -.infinity) + 4),
                                 batteryCurve((i.battery ?? -.infinity) + 4),
                                 i.appleTargetRPM ?? 0)
            let holdOK = lastIncreaseT.map { i.now - $0 >= 20 } ?? true
            if hysteretic <= 0 && holdOK {
                currentRPM = nil
                return .auto
            }
            if let cur = currentRPM { return .manual(rpm: cur) }
            return .auto
        }

        if let cur = currentRPM, desired < cur {
            // hysteresis: only decrease to what the curve wants at +4 °C
            let floorDesired = max(chipCurve((chipEma ?? -.infinity) + 4),
                                   batteryCurve((i.battery ?? -.infinity) + 4),
                                   i.appleTargetRPM ?? 0)
            desired = max(desired, floorDesired)
            if let li = lastIncreaseT, i.now - li < 20 { desired = cur }
            desired = max(desired, cur - 200 * dt)
        } else if let cur = currentRPM, desired > cur {
            desired = min(desired, cur + 500 * dt)
            if desired > cur { lastIncreaseT = i.now }
        } else if currentRPM == nil {
            lastIncreaseT = i.now
        }

        currentRPM = desired
        return .manual(rpm: desired)
    }
}
