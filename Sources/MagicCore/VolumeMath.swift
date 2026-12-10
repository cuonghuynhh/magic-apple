public enum VolumeMath {
    public static func apply(current: Double, deltaYMM: Double, heightMM: Double, sensitivity: Double = 1.0) -> Double {
        min(max(current + deltaYMM / heightMM * sensitivity, 0), 1)
    }
}
