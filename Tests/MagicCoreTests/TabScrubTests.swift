import Testing
@testable import MagicCore

private let geo = DeviceGeometry(widthMM: 160, heightMM: 115)

private func sample(dx: Double, t: Double, minX: Double = 0.5, maxX: Double = 0.5) -> ContinuousSample {
    ContinuousSample(deltaMM: SIMD2(dx, 0), minX: minX, maxX: maxX, timestamp: t)
}

@Test func stepsEvery10mm() {
    var s = TabScrubSession(geometry: geo, stepMM: 10)
    var total = 0
    var t = 0.0
    for _ in 0..<35 {
        t += 0.008
        total += s.feed(sample(dx: 1, t: t))
    }
    #expect(total == 3)
    #expect(s.netSteps == 3)
}

@Test func reverseSubtracts() {
    var s = TabScrubSession(geometry: geo, stepMM: 10)
    var total = 0
    var t = 0.0
    for _ in 0..<25 { t += 0.008; total += s.feed(sample(dx: 1, t: t)) }
    for _ in 0..<15 { t += 0.008; total += s.feed(sample(dx: -1, t: t)) }
    #expect(total == 1)
    #expect(s.netSteps == 1)
}

@Test func edgeDwellAutoRepeats() {
    var s = TabScrubSession(geometry: geo, stepMM: 10)
    var total = 0
    var t = 0.0
    // drag right up to the right edge
    for _ in 0..<30 { t += 0.008; total += s.feed(sample(dx: 1, t: t, maxX: 0.9)) }
    // sit at the edge, stationary
    for _ in 0..<Int(0.95 / 0.008) {
        t += 0.008
        total += s.feed(sample(dx: 0, t: t, maxX: 1.0))
    }
    // 3 from the drag + at least 3 repeats (0.35 s dwell then every 0.18 s over ~0.6 s)
    #expect(total >= 6)
    #expect(total <= 8)
}

@Test func inwardStopsRepeat() {
    var s = TabScrubSession(geometry: geo, stepMM: 10)
    var total = 0
    var t = 0.0
    for _ in 0..<30 { t += 0.008; total += s.feed(sample(dx: 1, t: t, maxX: 0.9)) }
    for _ in 0..<Int(0.6 / 0.008) { t += 0.008; total += s.feed(sample(dx: 0, t: t, maxX: 1.0)) }
    let before = total
    for _ in 0..<3 { t += 0.008; total += s.feed(sample(dx: -1, t: t, maxX: 0.98)) }
    // repeat must restart dwell; no repeats within the next 0.3 s
    for _ in 0..<Int(0.3 / 0.008) { t += 0.008; total += s.feed(sample(dx: 0, t: t, maxX: 1.0)) }
    #expect(total == before)
}
