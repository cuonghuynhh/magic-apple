import Foundation

public struct AdaptationNote: Codable, Equatable {
    public var t: Double
    public var text: String
    public init(t: Double, text: String) { self.t = t; self.text = text }
}

/// Self-tuning thresholds for the leak detector. Learns each system
/// process's healthy p95 cost per boot (EMA α=0.3), tightens/loosens
/// thresholds from measured restart outcomes, and penalizes nuisance
/// alerts via a rising minRestartGainMB. All user-facing text is plain
/// Vietnamese.
public struct MemoryLearner: Codable {
    public struct Baseline: Codable, Equatable {
        public var healthyMB: Double
        public var boots: Int
    }
    public struct Scorecard: Codable, Equatable {
        public var alerts = 0
        public var restartsAfterAlert = 0
        public var truePositives = 0
        public var falsePositives = 0
        public var missed = 0
        public var freedGBTotal = 0.0
        public var freedCount = 0
        public var accuracy: Double {
            let n = truePositives + falsePositives
            return n == 0 ? 0 : Double(truePositives) / Double(n)
        }
        public var avgFreedGB: Double { freedCount == 0 ? 0 : freedGBTotal / Double(freedCount) }
    }

    /// name → seed threshold MB (defaults cover the known leakers).
    public private(set) var watchlist: [String: Double] = [
        "fseventsd": 1024, "WiFiAgent": 512, "loginwindow": 1024,
        "mds": 2048, "mds_stores": 2048, "WindowServer": 3072,
    ]
    public private(set) var baselines: [String: Baseline] = [:]
    /// name → multiplier applied to healthyMB (default 10, bounds 5…40).
    public private(set) var multipliers: [String: Double] = [:]
    /// name → hard cap set by a "missed" restart; threshold() never
    /// exceeds it (a lower seed alone couldn't beat the learned cap).
    public private(set) var overrides: [String: Double] = [:]
    /// Restart measurements, newest last, for the detail window's list.
    public private(set) var restarts: [RestartRecord] = []
    public private(set) var minRestartGainMB = 2048.0
    public private(set) var scorecard = Scorecard()
    public private(set) var adaptations: [AdaptationNote] = []

    public struct RestartRecord: Codable, Equatable {
        public var t: Double
        public var freedSwapMB: Double
        /// largest freed process, if any shrank
        public var procName: String?
        public var procPreMB = 0.0
        public var procPostMB = 0.0
        public init(t: Double, freedSwapMB: Double, procName: String? = nil,
                    procPreMB: Double = 0, procPostMB: Double = 0) {
            self.t = t; self.freedSwapMB = freedSwapMB
            self.procName = procName
            self.procPreMB = procPreMB; self.procPostMB = procPostMB
        }
    }

    // per-boot accumulation for p95 (not persisted across boots anyway)
    private var bootCosts: [String: [Double]] = [:]
    private var bootStart: Double?
    private var snoozes: [Double] = []
    private var lastRestartAt: Double?

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case watchlist, baselines, multipliers, overrides, restarts,
             minRestartGainMB, scorecard, adaptations, snoozes, lastRestartAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        watchlist = try c.decodeIfPresent([String: Double].self, forKey: .watchlist)
            ?? MemoryLearner().watchlist
        baselines = try c.decodeIfPresent([String: Baseline].self, forKey: .baselines) ?? [:]
        multipliers = try c.decodeIfPresent([String: Double].self, forKey: .multipliers) ?? [:]
        overrides = try c.decodeIfPresent([String: Double].self, forKey: .overrides) ?? [:]
        restarts = try c.decodeIfPresent([RestartRecord].self, forKey: .restarts) ?? []
        minRestartGainMB = try c.decodeIfPresent(Double.self, forKey: .minRestartGainMB) ?? 2048
        scorecard = try c.decodeIfPresent(Scorecard.self, forKey: .scorecard) ?? Scorecard()
        adaptations = try c.decodeIfPresent([AdaptationNote].self, forKey: .adaptations) ?? []
        snoozes = try c.decodeIfPresent([Double].self, forKey: .snoozes) ?? []
        lastRestartAt = try c.decodeIfPresent(Double.self, forKey: .lastRestartAt)
    }

    public func threshold(_ name: String) -> Double {
        let seed = watchlist[name] ?? 4096
        var computed = seed
        if let b = baselines[name], b.boots >= 2 {
            let mult = multipliers[name] ?? 10
            let cap = watchlist[name] != nil ? seed * 4 : 4096
            computed = min(max(300, b.healthyMB * mult), cap)
        }
        if let o = overrides[name] { computed = min(computed, o) }
        return computed
    }

    /// Every sample: collects per-boot costs for baseline learning.
    /// A new bootTime finalizes the previous boot's p95s into the EMA.
    public mutating func observe(_ s: MemorySample, systemNames: Set<String>) {
        if bootStart != s.bootTime {
            finalizeBoot()
            bootStart = s.bootTime
            bootCosts = [:]
        }
        guard s.t - s.bootTime < 24 * 3600 else { return }
        for p in s.procs where systemNames.contains(p.name) {
            bootCosts[p.name, default: []].append(p.cost)
        }
    }

    private mutating func finalizeBoot() {
        for (name, costs) in bootCosts where costs.count >= 10 {
            let p95 = percentile(costs, 0.95)
            if var b = baselines[name] {
                b.healthyMB = b.healthyMB * 0.7 + p95 * 0.3
                b.boots += 1
                baselines[name] = b
            } else {
                baselines[name] = Baseline(healthyMB: p95, boots: 1)
            }
        }
    }

    /// Ground truth after a reboot: compares pre-shutdown vs post-boot.
    /// Returns plain-Vietnamese adaptation notes for the detail window.
    public mutating func recordRestart(pre preRaw: MemorySample, post postRaw: MemorySample,
                                       alertActiveBefore: Bool,
                                       predictedMB: Double?,
                                       systemNames: Set<String>,
                                       t: Double) -> [AdaptationNote] {
        let pre = preRaw.aggregated(), post = postRaw.aggregated()
        var notes: [AdaptationNote] = []
        lastRestartAt = t
        let freedSwap = pre.swapUsedMB - post.swapUsedMB
        scorecard.freedGBTotal += max(0, freedSwap) / 1024
        scorecard.freedCount += 1
        if alertActiveBefore { scorecard.restartsAfterAlert += 1 }

        // restart record for the history list (largest freed process)
        var rec = RestartRecord(t: t, freedSwapMB: freedSwap)
        var best = 0.0
        for p in pre.procs {
            let postCost = post.procs.first { $0.name == p.name }?.cost ?? 0
            let freed = p.cost - postCost
            if freed > best {
                best = freed
                rec.procName = p.name; rec.procPreMB = p.cost; rec.procPostMB = postCost
            }
        }
        restarts.append(rec)
        if restarts.count > 20 { restarts.removeFirst() }

        // leaks the monitor would have flagged on the pre sample
        let preLeaks = pre.procs.filter {
            $0.isSystem(watchlist: Set(watchlist.keys)) && $0.cost > threshold($0.name)
        }
        let freedLeak = preLeaks.reduce(0.0) { acc, p in
            let postCost = post.procs.first { $0.name == p.name }?.cost ?? 0
            return acc + max(0, p.cost - postCost)
        }

        if alertActiveBefore, let predictedMB {
            if freedLeak >= 0.5 * predictedMB {
                scorecard.truePositives += 1
                minRestartGainMB = max(2048, minRestartGainMB * 0.9)
                notes.append(note(t, "Restart giải phóng ~\(gb(freedLeak)) như dự đoán — cảnh báo đúng"))
            } else if freedLeak < 0.3 * predictedMB {
                scorecard.falsePositives += 1
                for p in preLeaks {
                    let m = min(40, (multipliers[p.name] ?? 10) * 1.5)
                    multipliers[p.name] = m
                    let freed = p.cost - (post.procs.first { $0.name == p.name }?.cost ?? 0)
                    notes.append(note(t, "Tăng ngưỡng \(p.name) vì lần restart trước chỉ giải phóng \(gb(freed))"))
                }
            }
        } else if !alertActiveBefore {
            // missed: a system daemon shrank massively across the restart
            for p in pre.procs where p.isSystem(watchlist: Set(watchlist.keys)) {
                let freed = p.cost - (post.procs.first { $0.name == p.name }?.cost ?? 0)
                if freed >= 2048 {
                    scorecard.missed += 1
                    if watchlist[p.name] == nil {
                        watchlist[p.name] = max(512, (baselines[p.name]?.healthyMB ?? p.cost / 2) * 2)
                        notes.append(note(t, "Đã thêm \(p.name) vào danh sách theo dõi"))
                    }
                    let cap = max(300, p.cost * 0.8)
                    if cap < threshold(p.name) {
                        overrides[p.name] = cap
                        notes.append(note(t, "Hạ ngưỡng \(p.name) xuống \(gb(cap)) — restart giải phóng \(gb(freed)) mà không báo trước"))
                    }
                }
            }
        }
        return notes
    }

    /// Trend-leak confirmed and its restart freed ≥ 500 MB → watch it too.
    public mutating func adopt(_ name: String, healthyMB: Double) {
        guard watchlist[name] == nil else { return }
        watchlist[name] = max(512, healthyMB * 2)
    }

    /// User snoozed. Three snoozes in 3 days with no restart and no
    /// pressure → the alerts were noise: raise the restart bar.
    public mutating func recordSnooze(t: Double, underPressure: Bool) {
        snoozes.append(t)
        snoozes = snoozes.filter { t - $0 < 3 * 86400 }
        let recentRestart = lastRestartAt.map { t - $0 < 3 * 86400 } ?? false
        if snoozes.count >= 3 && !underPressure && !recentRestart {
            minRestartGainMB = min(8192, minRestartGainMB * 1.25)
            snoozes = []
        }
    }

    public mutating func countAlert() { scorecard.alerts += 1 }

    private mutating func note(_ t: Double, _ text: String) -> AdaptationNote {
        let n = AdaptationNote(t: t, text: text)
        adaptations.append(n)
        if adaptations.count > 50 { adaptations.removeFirst() }
        return n
    }

    private func percentile(_ v: [Double], _ q: Double) -> Double {
        let s = v.sorted()
        return s[min(s.count - 1, Int((Double(s.count - 1) * q).rounded(.up)))]
    }

    private func gb(_ mb: Double) -> String {
        let g = mb / 1024
        return g >= 1
            ? String(format: "%.1f", g).replacingOccurrences(of: ".", with: ",") + " GB"
            : "\(Int(mb)) MB"
    }
}
