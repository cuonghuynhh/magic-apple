import Foundation

public enum VolumeKey: Equatable {
    /// Bare media key — 1/16 of the volume range.
    case coarseUp, coarseDown
    /// ⇧⌥ media key — 1/64 of the volume range.
    case fineUp, fineDown
}

public enum VolumeMove: Equatable {
    /// Big gap: preset the volume to target ∓ 1/16 via CoreAudio, then one
    /// coarse media key lands on ≈target and draws the HUD there.
    case jump(preset: Double, up: Bool)
    case key(VolumeKey)
}

public enum VolumePacer {
    /// Next move to bring `current` toward `target`, or nil within half a
    /// fine step. |d| > 0.15 jumps (preset + one coarse key); coarse keys
    /// close medium gaps; fine keys keep the HUD moving smoothly near target.
    public static func nextMove(target: Double, current: Double) -> VolumeMove? {
        let d = target - current
        if d > 0.15 { return .jump(preset: min(max(target - 1.0 / 16, 0), 1), up: true) }
        if d < -0.15 { return .jump(preset: min(max(target + 1.0 / 16, 0), 1), up: false) }
        if d >= 1.0 / 16 + 1.0 / 128 { return .key(.coarseUp) }
        if d <= -(1.0 / 16 + 1.0 / 128) { return .key(.coarseDown) }
        if d >= 1.0 / 128 { return .key(.fineUp) }
        if d <= -1.0 / 128 { return .key(.fineDown) }
        return nil
    }
}
