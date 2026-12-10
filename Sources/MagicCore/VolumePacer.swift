import Foundation

public enum VolumeKey: Equatable {
    /// Bare media key — 1/16 of the volume range.
    case coarseUp, coarseDown
    /// ⇧⌥ media key — 1/64 of the volume range.
    case fineUp, fineDown
}

public enum VolumePacer {
    /// Next media key to post to move `current` toward `target`, or nil within
    /// half a fine step. Coarse keys close big gaps; fine keys keep the HUD
    /// moving smoothly near the target. Key-only: never write CoreAudio here —
    /// jump mode oscillated in real use.
    public static func nextKey(target: Double, current: Double) -> VolumeKey? {
        let d = target - current
        if d >= 1.0 / 16 + 1.0 / 128 { return .coarseUp }
        if d <= -(1.0 / 16 + 1.0 / 128) { return .coarseDown }
        if d >= 1.0 / 128 { return .fineUp }
        if d <= -1.0 / 128 { return .fineDown }
        return nil
    }
}

extension VolumeKey {
    public var isUp: Bool { self == .coarseUp || self == .fineUp }
}

/// Pacer safety guards: catch-up cap, direction guard, timeout pause.
public struct VolumeGuards {
    public static let catchUpCap = 0.400
    public private(set) var consecutiveTimeouts = 0
    private var lastFingerDir = 0
    private var endedAt: Double?

    public init() {}

    public mutating func feed(deltaY: Double) {
        if deltaY > 0.001 { lastFingerDir = 1 } else if deltaY < -0.001 { lastFingerDir = -1 }
        consecutiveTimeouts = 0   // pause lasts only until the next sample
    }

    public mutating func end(at t: Double) { endedAt = t }
    public mutating func noteLanded() { consecutiveTimeouts = 0 }
    public mutating func noteTimeout() { consecutiveTimeouts += 1 }

    /// Whether posting `key` is allowed right now. `d` = target − current.
    public func allowKey(_ key: VolumeKey, d: Double, at t: Double) -> Bool {
        if let e = endedAt, t - e > Self.catchUpCap { return false }
        if consecutiveTimeouts >= 3 { return false }
        // during the gesture never post a key opposite to the finger's
        // direction — overshoot corrections belong to post-end catch-up
        if endedAt == nil, lastFingerDir != 0, key.isUp != (lastFingerDir > 0) {
            return false
        }
        return true
    }
}
