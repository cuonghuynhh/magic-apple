import Testing
@testable import MagicCore

@Test func volumeRelative() {
    #expect(VolumeMath.apply(current: 0.5, deltaYMM: 57.5, heightMM: 115) == 1.0)
    #expect(VolumeMath.apply(current: 0.5, deltaYMM: -28.75, heightMM: 115) == 0.25)
    #expect(VolumeMath.apply(current: 0.9, deltaYMM: 57.5, heightMM: 115) == 1.0)
    #expect(VolumeMath.apply(current: 0.1, deltaYMM: -57.5, heightMM: 115) == 0.0)
}

@Test func stepsEveryHeightOver64() {
    var s = VolumeStepper(heightMM: 77)
    var total = 0
    for _ in 0..<154 { total += s.feed(deltaYMM: 0.5) }
    #expect(total == 64)
}

@Test func volumeReverseSubtracts() {
    var s = VolumeStepper(heightMM: 64)   // stepMM = 1
    #expect(s.feed(deltaYMM: 3) == 3)     // acc 0
    #expect(s.feed(deltaYMM: 1.5) == 1)   // acc 0.5
    #expect(s.feed(deltaYMM: -1.2) == 0)  // acc -0.7 (pays back residual first)
    #expect(s.feed(deltaYMM: -0.5) == -1) // acc -0.2
}

@Test func smallJitterNoSteps() {
    var s = VolumeStepper(heightMM: 77)
    var total = 0
    for _ in 0..<50 { total += s.feed(deltaYMM: 0.3); total += s.feed(deltaYMM: -0.3) }
    #expect(total == 0)
}
