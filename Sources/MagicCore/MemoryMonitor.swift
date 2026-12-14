import Foundation

public struct MemorySample {
    public var t: Double
    public var bootTime: Double
    public var swapUsedMB: Double
    public var pressureLevel: Int
    public var procs: [ProcSample]

    public init(t: Double, bootTime: Double, swapUsedMB: Double,
                pressureLevel: Int, procs: [ProcSample]) {
        self.t = t
        self.bootTime = bootTime
        self.swapUsedMB = swapUsedMB
        self.pressureLevel = pressureLevel
        self.procs = procs
    }

    /// Collapses same-name processes into one (summed mem + cmprs).
    public func aggregated() -> MemorySample {
        var byName: [String: ProcSample] = [:]
        for p in procs {
            if var a = byName[p.name] {
                a.memMB += p.memMB
                a.cmprsMB += p.cmprsMB
                byName[p.name] = a
            } else {
                byName[p.name] = p
            }
        }
        var out = self
        out.procs = Array(byName.values)
        return out
    }
}

public struct Leak: Equatable {
    public enum Reason: Equatable { case threshold, trend(slopeMBph: Double) }
    public var name: String
    public var sizeMB: Double
    public var reason: Reason
}

public enum Recommendation: Equatable {
    case none
    case restart(estimatedFreeMB: Double)
    case reduceApp(name: String, mb: Double)

    public var kind: String {
        switch self {
        case .none: return "none"
        case .restart: return "restart"
        case .reduceApp: return "reduceApp"
        }
    }
}

public struct NamedMB: Equatable {
    public var name: String
    public var mb: Double
}

public struct MemoryAssessment: Equatable {
    public init() {}
    public var leaks: [Leak] = []
    public var leakTotalMB = 0.0
    public var underPressure = false
    public var topConsumer: NamedMB?
    public var recommendation: Recommendation = .none
}

public enum MemoryEvent: Equatable {
    case alert(Recommendation)
    case cleared
}

/// Detects runaway system daemons (threshold + 6 h trend) and sustained
/// memory pressure, then recommends restart (only when the leaks would
/// free enough) or cutting a user app. Alerts are debounced 2 samples
/// and cooled down 6 h per kind (+50% leak growth re-alerts).
public struct MemoryMonitor {
    public var learner = MemoryLearner()
    public private(set) var last = MemoryAssessment()

    private var history: [String: [(t: Double, cost: Double)]] = [:]
    private var lastBootTime: Double = 0
    private var pressureSince: Double?
    private var swapSince: Double?
    private var pending: Recommendation?
    private var pendingN = 0
    private var current: Recommendation = .none
    private var clearN = 0
    private var lastAlertAt: [String: Double] = [:]
    private var lastAlertLeakMB = 0.0
    private var suppressed: Recommendation?

    public init() {}

    /// True while a `.alert` was emitted and not yet `.cleared`.
    public var alertActive: Bool { current != .none }

    public mutating func observe(_ sample: MemorySample) -> (MemoryAssessment, MemoryEvent?) {
        // same-name processes ("mds_stores", "Orca Helper") act as one
        let s = sample.aggregated()
        // Trend history is per boot — a step change across a reboot is
        // not a leak.
        if s.bootTime != lastBootTime {
            history.removeAll()
            lastBootTime = s.bootTime
        }
        let watch = Set(learner.watchlist.keys)
        learner.observe(s, systemNames: Set(s.procs
            .filter { $0.isSystem(watchlist: watch) }.map(\.name)))

        var leaks: [Leak] = []
        for p in s.procs where p.isSystem(watchlist: watch) {
            if p.cost > learner.threshold(p.name) {
                leaks.append(Leak(name: p.name, sizeMB: p.cost, reason: .threshold))
            } else if let slope = trendLeak(name: p.name, at: s.t, boot: s.bootTime) {
                leaks.append(Leak(name: p.name, sizeMB: p.cost, reason: .trend(slopeMBph: slope)))
            }
            history[p.name, default: []].append((s.t, p.cost))
            history[p.name] = history[p.name]!.filter { s.t - $0.t <= 6 * 3600 }
        }
        leaks.sort { $0.sizeMB > $1.sizeMB }
        let leakTotal = leaks.reduce(0) { $0 + $1.sizeMB }

        // STRONG sustained pressure only: level ≥ 4 (2 is normal on a
        // busy 16 GB Mac) or swap > 8 GB, held ≥ 30 min
        if s.pressureLevel >= 4 { pressureSince = pressureSince ?? s.t } else { pressureSince = nil }
        if s.swapUsedMB > 8192 { swapSince = swapSince ?? s.t } else { swapSince = nil }
        let underPressure = (pressureSince.map { s.t - $0 >= 1800 } ?? false)
            || (swapSince.map { s.t - $0 >= 1800 } ?? false)

        let topUser = s.procs.filter { !$0.isSystem(watchlist: watch) }
            .max { $0.cost < $1.cost }

        let want: Recommendation
        if leakTotal >= learner.minRestartGainMB {
            want = .restart(estimatedFreeMB: leakTotal)
        } else if underPressure, let topUser {
            want = .reduceApp(name: topUser.name, mb: topUser.cost)
        } else {
            want = .none
        }

        var ev: MemoryEvent?
        // debounce: candidate must hold for 2 consecutive samples
        if sameKind(want, pending) { pendingN += 1 } else { pending = want; pendingN = 1 }
        if want != .none && pendingN >= 2 && !sameKind(want, current) {
            current = want
            ev = fireAlert(want, leakTotal: leakTotal, t: s.t)
        }
        // alert already up: refresh the estimate, and re-alert once the
        // leaks grew ≥ 50% since the last alert
        if want != .none && sameKind(want, current) {
            current = want
            if leakTotal >= lastAlertLeakMB * 1.5 {
                if let e = fireAlert(want, leakTotal: leakTotal, t: s.t) { ev = ev ?? e }
            }
        }
        if want == .none && current != .none {
            clearN += 1
            if clearN >= 2 {
                current = .none
                suppressed = nil
                ev = .cleared
            }
        } else if want != .none {
            clearN = 0
        }
        // an alert held back by cooldown fires once it lapses
        if let sup = suppressed, sup.kind == want.kind {
            if let e = fireAlert(want, leakTotal: leakTotal, t: s.t) { ev = e }
        } else if want == .none {
            suppressed = nil
        }

        var a = MemoryAssessment()
        a.leaks = leaks
        a.leakTotalMB = leakTotal
        a.underPressure = underPressure
        a.topConsumer = s.procs.max { $0.cost < $1.cost }
            .map { NamedMB(name: $0.name, mb: $0.cost) }
        a.recommendation = current
        last = a
        return (a, ev)
    }

    /// Forget all per-process trend history (display configuration change —
    /// a re-arranged/added screen reshapes WindowServer's footprint).
    public mutating func resetTrends() {
        history.removeAll()
    }

    /// Least-squares slope over the proc's costs in the last 6 h: needs
    /// ≥30 samples spanning ≥5.5 h, ≥2 h uptime (warm-up isn't a leak),
    /// slope >100 MB/h, R²≥0.8, growth ≥500 MB — and a SUSTAINED climb:
    /// each time-half of the window must slope >50 MB/h itself, so a
    /// single step up then flat can't qualify.
    private func trendLeak(name: String, at t: Double, boot: Double) -> Double? {
        guard t - boot >= 7200,
              let pts = history[name]?.filter({ t - $0.t <= 6 * 3600 }),
              pts.count >= 30,
              let first = pts.first, let last = pts.last,
              last.t - first.t >= 5.5 * 3600 else { return nil }
        let n = Double(pts.count)
        let mx = pts.reduce(0) { $0 + $1.t } / n
        let my = pts.reduce(0) { $0 + $1.cost } / n
        var sxx = 0.0, sxy = 0.0, syy = 0.0
        for p in pts {
            sxx += (p.t - mx) * (p.t - mx)
            sxy += (p.t - mx) * (p.cost - my)
            syy += (p.cost - my) * (p.cost - my)
        }
        guard sxx > 0, syy > 0 else { return nil }
        let slope = sxy / sxx * 3600  // MB per hour
        let r2 = sxy * sxy / (sxx * syy)
        let growth = last.cost - first.cost
        guard slope > 100, r2 >= 0.8, growth >= 500 else { return nil }
        let mid = pts.count / 2
        guard slopeMBph(Array(pts[..<mid])) > 50,
              slopeMBph(Array(pts[mid...])) > 50 else { return nil }
        return slope
    }

    private func slopeMBph(_ pts: [(t: Double, cost: Double)]) -> Double {
        guard pts.count >= 2 else { return 0 }
        let n = Double(pts.count)
        let mx = pts.reduce(0) { $0 + $1.t } / n
        let my = pts.reduce(0) { $0 + $1.cost } / n
        var sxx = 0.0, sxy = 0.0
        for p in pts { sxx += (p.t - mx) * (p.t - mx); sxy += (p.t - mx) * (p.cost - my) }
        guard sxx > 0 else { return 0 }
        return sxy / sxx * 3600
    }

    private func sameKind(_ a: Recommendation, _ b: Recommendation?) -> Bool {
        guard let b else { return a == .none }
        switch (a, b) {
        case (.none, .none): return true
        case (.restart, .restart): return true
        case (.reduceApp(let x, _), .reduceApp(let y, _)): return x == y
        default: return false
        }
    }

    private mutating func fireAlert(_ r: Recommendation, leakTotal: Double,
                                    t: Double) -> MemoryEvent? {
        let kind = r.kind
        if let last = lastAlertAt[kind], t - last < 6 * 3600,
           leakTotal < lastAlertLeakMB * 1.5 {
            suppressed = r
            return nil  // held back; fires once the cooldown lapses
        }
        lastAlertAt[kind] = t
        lastAlertLeakMB = leakTotal
        suppressed = nil
        learner.countAlert()
        return .alert(r)
    }
}
