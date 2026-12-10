import Foundation

/// Decides whether a swallowed 4-finger click should fire. Fires once when
/// pressure reaches `threshold` or stage 2 (force click); if no pressure
/// events were ever seen, falls back to firing only for presses ≥120 ms.
public struct FourFingerClickGate {
    public static let minPressDuration = 0.120

    public private(set) var fired = false
    public private(set) var pressureEvents = 0
    public private(set) var maxPressure = 0.0
    public private(set) var maxStage = 0
    private var beganAt = 0.0
    private let threshold: Double

    public init(threshold: Double) {
        self.threshold = min(max(threshold, 0), 1)
    }

    public mutating func begin(at t: Double) {
        fired = false
        pressureEvents = 0
        maxPressure = 0
        maxStage = 0
        beganAt = t
    }

    /// Returns true the first time the press qualifies.
    public mutating func pressure(_ p: Double, stage: Int) -> Bool {
        pressureEvents += 1
        maxPressure = max(maxPressure, p)
        maxStage = max(maxStage, stage)
        if !fired, stage >= 2 || p >= threshold {
            fired = true
            return true
        }
        return false
    }

    /// Mouse-up: fallback fire only when no pressure events were seen and the
    /// press lasted long enough that it isn't a light brush.
    public mutating func end(at t: Double) -> Bool {
        guard !fired, pressureEvents == 0, t - beganAt >= Self.minPressDuration else { return false }
        fired = true
        return true
    }
}
