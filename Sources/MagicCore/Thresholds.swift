public enum ThresholdKey: String, Codable, CaseIterable {
    case tapMaxDuration, tapMaxMovementMM, edgeZoneMM, directionLockMM, swipeMinMM, tipTapRestMaxMoveMM, tabStepMM
}

public struct Thresholds: Codable, Equatable {
    private var values: [ThresholdKey: Double]

    public init(values: [ThresholdKey: Double] = [:]) {
        var v = Thresholds.defaultValues
        values.forEach { v[$0.key] = $0.value }
        self.values = v
    }

    public subscript(key: ThresholdKey) -> Double {
        get { values[key] ?? Thresholds.defaultValues[key]! }
        set { values[key] = newValue }
    }

    private static let defaultValues: [ThresholdKey: Double] = [
        .tapMaxDuration: 0.20,
        .tapMaxMovementMM: 2.5,
        .edgeZoneMM: 10,
        .directionLockMM: 4,
        .swipeMinMM: 12,
        .tipTapRestMaxMoveMM: 1.5,
        .tabStepMM: 10,
    ]

    public static let `default` = Thresholds()

    public static func bounds(_ key: ThresholdKey) -> ClosedRange<Double> {
        switch key {
        case .tapMaxDuration: 0.12...0.30
        case .tapMaxMovementMM: 1.5...4.0
        case .edgeZoneMM: 6...16
        case .directionLockMM: 2.5...6
        case .swipeMinMM: 8...20
        case .tipTapRestMaxMoveMM: 0.8...3.0
        case .tabStepMM: 6...16
        }
    }

    public static func step(_ key: ThresholdKey) -> Double {
        switch key {
        case .tapMaxDuration: 0.01
        case .tapMaxMovementMM: 0.25
        case .edgeZoneMM: 0.5
        case .directionLockMM: 0.25
        case .swipeMinMM: 1
        case .tipTapRestMaxMoveMM: 0.1
        case .tabStepMM: 0.5
        }
    }

    public mutating func adjust(_ key: ThresholdKey, by steps: Int) {
        let r = Thresholds.bounds(key)
        self[key] = min(max(self[key] + Thresholds.step(key) * Double(steps), r.lowerBound), r.upperBound)
    }
}
