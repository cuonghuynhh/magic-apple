public struct TabScrubSession {
    public init(geometry: DeviceGeometry, stepMM: Double) {
        self.geometry = geometry
        self.stepMM = stepMM
    }

    public private(set) var netSteps = 0

    private let geometry: DeviceGeometry
    private let stepMM: Double
    private var acc = 0.0
    private var lastDir = 0
    private var recent: [(t: Double, absDx: Double)] = []
    private var dwellStart: Double?
    private var nextRepeat = 0.0
    private var inward = 0.0

    public mutating func feed(_ s: ContinuousSample) -> Int {
        var steps = 0
        acc += s.deltaMM.x
        while acc >= stepMM { acc -= stepMM; steps += 1 }
        while acc <= -stepMM { acc += stepMM; steps -= 1 }
        if steps > 0 { lastDir = 1 } else if steps < 0 { lastDir = -1 }

        recent.append((s.timestamp, abs(s.deltaMM.x)))
        recent.removeAll { s.timestamp - $0.t > 0.15 }
        let recentMove = recent.reduce(0) { $0 + $1.absDx }

        let atEdge = lastDir > 0 ? s.maxX >= 1 - 8 / geometry.widthMM
                                : lastDir < 0 && s.minX <= 8 / geometry.widthMM
        let dx = s.deltaMM.x
        if lastDir != 0, dx * Double(lastDir) < 0 {
            inward += -dx * Double(lastDir)
        } else {
            inward = 0
        }
        guard lastDir != 0, atEdge, recentMove < 1, inward <= 2 else {
            dwellStart = nil
            netSteps += steps
            return steps
        }

        if inward > 2 { dwellStart = nil }
        if dwellStart == nil {
            dwellStart = s.timestamp
            nextRepeat = s.timestamp + 0.35
        }
        if s.timestamp >= nextRepeat {
            steps += lastDir
            nextRepeat += 0.18
        }
        netSteps += steps
        return steps
    }
}
