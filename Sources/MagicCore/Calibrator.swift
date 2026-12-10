public enum CalibrationSignal: Equatable {
    case fired(Trigger, at: Double)
    case nearMiss(Trigger, ThresholdKey, at: Double)
    case scrubEnded(netSteps: Int, at: Double)
}

public struct Calibrator {
    public init(thresholds: Thresholds) {
        self.thresholds = thresholds
    }

    public private(set) var thresholds: Thresholds
    private var recent: [CalibrationSignal] = []
    private let window = 1.5

    public mutating func record(_ s: CalibrationSignal) -> Bool {
        let t = Self.at(s)
        recent.removeAll { t - Self.at($0) > window }
        switch s {
        case .fired(let trig, _):
            if case .tipTap(let side) = trig {
                let opposite: Side = side == .left ? .right : .left
                if let i = recent.firstIndex(where: {
                    if case .fired(.tipTap(opposite), _) = $0 { return true }
                    return false
                }) {
                    recent.remove(at: i)
                    thresholds.adjust(.tapMaxDuration, by: -1)
                    thresholds.adjust(.tipTapRestMaxMoveMM, by: -1)
                    return true
                }
            }
            if let i = recent.firstIndex(where: {
                if case .nearMiss(trig, _, _) = $0 { return true }
                return false
            }), case .nearMiss(_, let key, _) = recent[i] {
                recent.remove(at: i)
                thresholds.adjust(key, by: 1)
                return true
            }
        case .scrubEnded(let n, _):
            if n != 0, let i = recent.firstIndex(where: {
                if case .scrubEnded(let m, _) = $0 { return abs(m) == 1 && (m < 0) != (n < 0) }
                return false
            }) {
                recent.remove(at: i)
                thresholds.adjust(.tabStepMM, by: 1)
                return true
            }
        case .nearMiss:
            break
        }
        recent.append(s)
        return false
    }

    private static func at(_ s: CalibrationSignal) -> Double {
        switch s {
        case .fired(_, let t), .nearMiss(_, _, let t), .scrubEnded(_, let t): t
        }
    }
}
