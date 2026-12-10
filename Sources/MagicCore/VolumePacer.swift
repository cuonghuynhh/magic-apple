import Foundation

public enum VolumeKey: Equatable {
    /// Bare media key — 1/16 of the volume range.
    case coarseUp, coarseDown
    /// ⇧⌥ media key — 1/64 of the volume range.
    case fineUp, fineDown
}

public enum VolumePacer {
    /// Next media key to post to move `current` toward `target`, or nil when
    /// within half a fine step. Coarse keys close big gaps quickly; fine keys
    /// keep the HUD moving smoothly near the target.
    public static func nextKey(target: Double, current: Double) -> VolumeKey? {
        let d = target - current
        if d >= 1.0 / 16 + 1.0 / 128 { return .coarseUp }
        if d <= -(1.0 / 16 + 1.0 / 128) { return .coarseDown }
        if d >= 1.0 / 128 { return .fineUp }
        if d <= -1.0 / 128 { return .fineDown }
        return nil
    }
}
