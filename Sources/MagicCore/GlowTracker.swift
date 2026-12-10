public enum GlowLevel: Equatable { case none, attention, alert }

public enum Trend: Equatable {
    case rising(Double)   // carries °C/s
    case falling
    case stable
}

/// Converts a 1 Hz temperature stream into a hysteretic glow level plus a
/// damped trend. Levels only go up after 5 consecutive samples ≥ the
/// threshold, and only go down after 10 consecutive samples below
/// (threshold − 3) — a single hot/cold blip never flickers the bar.
/// The trend is a least-squares slope over the last ≤8 samples classified
/// at ±0.4 °C/s, and only changes after a class holds for 3 consecutive
/// samples (a rising rate may update freely while staying rising).
public struct GlowTracker {
    private let attention: Double
    private let alert: Double
    private var upAttention = 0
    private var upAlert = 0
    private var downAttention = 0
    private var downAlert = 0
    private var lastT: Double?
    /// Last ≤8 samples (time, temp) for the least-squares trend.
    private var recent: [(Double, Double)] = []
    private var pending: Trend?
    private var pendingCount = 0

    public private(set) var level: GlowLevel = .none
    public private(set) var trend: Trend = .stable

    /// chip: 90/100 · battery: 36/40.
    public init(attention: Double, alert: Double) {
        self.attention = attention
        self.alert = alert
    }

    /// Call once per 1 s tick. A missing reading simply isn't sampled.
    public mutating func sample(_ t: Double, at time: Double) {
        lastT = t
        recent.append((time, t))
        if recent.count > 8 { recent.removeFirst() }
        if recent.count >= 4 {
            let slope = Self.slope(of: recent)
            let cls: Trend = slope > 0.4 ? .rising(slope) : slope < -0.4 ? .falling : .stable
            if Self.kind(of: cls) == Self.kind(of: trend) {
                if case .rising = cls { trend = cls }
                pending = nil
                pendingCount = 0
            } else {
                if let p = pending, Self.kind(of: p) == Self.kind(of: cls) {
                    pending = cls
                    pendingCount += 1
                } else {
                    pending = cls
                    pendingCount = 1
                }
                if pendingCount >= 3 {
                    trend = cls
                    pending = nil
                    pendingCount = 0
                }
            }
        }

        // boundary counters
        upAttention = t >= attention ? upAttention + 1 : 0
        upAlert = t >= alert ? upAlert + 1 : 0
        downAttention = t < attention - 3 ? downAttention + 1 : 0
        downAlert = t < alert - 3 ? downAlert + 1 : 0

        switch level {
        case .none:
            if upAttention >= 5 { level = .attention }
        case .attention:
            if upAlert >= 5 { level = .alert }
            else if downAttention >= 10 { level = .none }
        case .alert:
            if downAlert >= 10 { level = .attention }
        }
    }

    /// 0 at .none; at .attention, linear 0…1 from `attention` to `alert - 1`
    /// (clamped); 1 at .alert.
    public var spread: Double {
        switch level {
        case .none: return 0
        case .alert: return 1
        case .attention:
            guard let t = lastT else { return 0 }
            return min(1, max(0, (t - attention) / (alert - 1 - attention)))
        }
    }

    /// Period for the rising-glow travel animation: clamp(6 / rate, 2, 6).
    public static func risePeriod(rate: Double) -> Double {
        min(6, max(2, 6 / rate))
    }

    private static func kind(of t: Trend) -> Int {
        switch t {
        case .rising: return 1
        case .falling: return 2
        case .stable: return 3
        }
    }

    private static func slope(of pts: [(Double, Double)]) -> Double {
        let n = Double(pts.count)
        let mx = pts.map(\.0).reduce(0, +) / n
        let my = pts.map(\.1).reduce(0, +) / n
        var num = 0.0, den = 0.0
        for (x, y) in pts {
            num += (x - mx) * (y - my)
            den += (x - mx) * (x - mx)
        }
        return den > 0 ? num / den : 0
    }
}
