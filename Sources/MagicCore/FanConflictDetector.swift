/// Detects a foreign fan controller fighting our manual writes.
///
/// Called once per tick *before* sending this tick's command. The SMC
/// readback at that point reflects the rpm we sent on the *previous*
/// tick — compare it against `prevSent`, never against the command we
/// are about to send (the old code compared against this tick's new
/// command, so any ramp > 200 rpm/s looked like a conflict).
public struct FanConflictDetector {
    private var consecutiveForeign = 0

    public init() {}

    /// - Parameters:
    ///   - readMode: `F0Md` readback (0 = Apple auto).
    ///   - readTarget: `F0Tg` readback, nil if unread.
    ///   - prevSent: rpm we sent on the previous tick; nil if the last
    ///     command was `.auto` (nothing of ours to compare against).
    ///   - sentAgo: seconds since that send — too recent and the SMC
    ///     may not have applied it yet, so the observation is skipped.
    /// - Returns: true once 3 consecutive foreign observations occur
    ///   (counter then resets).
    public mutating func observe(readMode: UInt8, readTarget: Double?,
                                 prevSent: Double?, sentAgo: Double,
                                 now: Double) -> Bool {
        guard let prev = prevSent, sentAgo >= 0.5 else { return false }
        let foreign = readMode == 0 ||
            (readTarget.map { abs($0 - prev) > 100 } ?? false)
        if foreign {
            consecutiveForeign += 1
        } else {
            consecutiveForeign = 0
        }
        guard consecutiveForeign >= 3 else { return false }
        consecutiveForeign = 0
        return true
    }
}
