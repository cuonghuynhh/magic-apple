public enum VolumeMath {
    /// Velocity-dependent gain, like pointer acceleration: precise below
    /// 20 mm/s, boosts up to `maxGain` at 150 mm/s, smoothstep in between.
    public static func gain(speedMMPerS: Double, base: Double = 1.25, max maxGain: Double = 3.0) -> Double {
        let t = min(max((speedMMPerS - 20) / 130, 0), 1)
        let s = t * t * (3 - 2 * t)
        return base + (maxGain - base) * s
    }

    public static func apply(current: Double, deltaYMM: Double, heightMM: Double, sensitivity: Double = 1.0) -> Double {
        min(max(current + deltaYMM / heightMM * sensitivity, 0), 1)
    }
}
