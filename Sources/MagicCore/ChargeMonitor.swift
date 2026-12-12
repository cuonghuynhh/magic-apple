import Foundation

public struct ChargeSample {
    public var t: Double
    public var onAC: Bool
    public var adapterW: Double?   // advertised watts
    public var adapterV: Double?   // advertised volts
    public var inV: Double?        // VD0R measured DC-in volts
    public var inW: Double?        // PDTR measured DC-in watts
    public var systemW: Double?    // PSTR total system watts

    public init(t: Double, onAC: Bool, adapterW: Double? = nil,
                adapterV: Double? = nil, inV: Double? = nil,
                inW: Double? = nil, systemW: Double? = nil) {
        self.t = t
        self.onAC = onAC
        self.adapterW = adapterW
        self.adapterV = adapterV
        self.inV = inV
        self.inW = inW
        self.systemW = systemW
    }
}

public enum ChargeProblem: Equatable {
    case lowVoltage          // contract fell back to ~5 V
    case underpowered        // input well below what the adapter offers
    case loadExceedsAdapter  // system draws more than the adapter offers
}

public enum ChargeEvent: Equatable {
    case alert(ChargeProblem)
    case recovered
}

/// Detects a bad USB-C PD contract or a sustained charging deficit from
/// live SMC power readings. Deficits are judged on the mean of the last
/// 30 s (needs ≥25 s of window); a problem must hold 15 s before alerting,
/// recovery needs 10 s of healthy, alerts are rate-limited to one per 60 s.
public struct ChargeMonitor {
    /// The currently confirmed problem, if any.
    public private(set) var problem: ChargeProblem?
    /// True while inside the 10 s post-plug settling window.
    public private(set) var settling = false

    private var plugAt: Double?
    private var window: [(t: Double, deficit: Double)] = []
    private var candidate: ChargeProblem?
    private var candidateStart: Double = 0
    private var healthyStart: Double?
    private var lastAlertAt = -Double.infinity
    private var alertPending = false

    public init() {}

    public mutating func observe(_ s: ChargeSample) -> ChargeEvent? {
        guard s.onAC else {
            self = ChargeMonitor()
            return nil
        }
        guard let inV = s.inV, let inW = s.inW, let sys = s.systemW else { return nil }
        if plugAt == nil { plugAt = s.t }
        settling = s.t - plugAt! < 10

        window.append((s.t, sys - inW))
        while let first = window.first, s.t - first.t > 30 { window.removeFirst() }
        if settling { return nil }

        let ready = s.t - (window.first?.t ?? s.t) >= 25
        let mean = window.reduce(0.0) { $0 + $1.deficit } / Double(window.count)

        var cand: ChargeProblem?
        if let av = s.adapterV, av >= 9, inV < 0.8 * av {
            cand = .lowVoltage
        } else if ready, mean > 2 {
            cand = s.adapterW.map { inW >= 0.85 * $0 } == true
                ? .loadExceedsAdapter : .underpowered
        }
        let healthy = cand == nil && ready && mean < 0.5

        if cand != candidate {
            candidate = cand
            candidateStart = s.t
        }

        // new confirmation, or a confirmed problem changing kind
        if let cand, s.t - candidateStart >= 15, problem != cand {
            problem = cand
            healthyStart = nil
            return fireAlert(s)
        }
        if problem == nil { return nil }
        if healthy {
            if healthyStart == nil { healthyStart = s.t }
            if s.t - healthyStart! >= 10 {
                problem = nil
                candidate = nil
                alertPending = false
                return .recovered
            }
        } else {
            healthyStart = nil
            if alertPending, s.t - lastAlertAt >= 60 {
                return fireAlert(s)
            }
        }
        return nil
    }

    private mutating func fireAlert(_ s: ChargeSample) -> ChargeEvent? {
        guard s.t - lastAlertAt >= 60 else {
            alertPending = true
            return nil
        }
        lastAlertAt = s.t
        alertPending = false
        return .alert(problem!)
    }
}
