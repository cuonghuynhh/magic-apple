/// Converts vertical drag distance into discrete media-key steps.
/// Full trackpad height = `stepsPerFullHeight` steps; residual kept;
/// reversing direction first pays back the residual.
public struct VolumeStepper {
    public init(heightMM: Double, stepsPerFullHeight: Int = 64) {
        self.heightMM = heightMM
        self.stepsPerFullHeight = stepsPerFullHeight
    }

    private let heightMM: Double
    private let stepsPerFullHeight: Int
    private var acc = 0.0

    public mutating func feed(deltaYMM: Double) -> Int {
        acc += deltaYMM
        let stepMM = heightMM / Double(stepsPerFullHeight)
        var steps = 0
        while acc >= stepMM { acc -= stepMM; steps += 1 }
        while acc <= -stepMM { acc += stepMM; steps -= 1 }
        return steps
    }
}
