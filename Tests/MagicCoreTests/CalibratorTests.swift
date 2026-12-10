import Testing
@testable import MagicCore

@Test func tipTapReversalTightens() {
    var c = Calibrator(thresholds: .default)
    #expect(c.record(.fired(.tipTap(side: .left), at: 0)) == false)
    #expect(c.record(.fired(.tipTap(side: .right), at: 0.5)) == true)
    #expect(abs(c.thresholds[.tapMaxDuration] - 0.19) < 1e-9)
    #expect(abs(c.thresholds[.tipTapRestMaxMoveMM] - 1.4) < 1e-9)
}

@Test func scrubReversalWidensStep() {
    var c = Calibrator(thresholds: .default)
    #expect(c.record(.scrubEnded(netSteps: 1, at: 0)) == false)
    #expect(c.record(.scrubEnded(netSteps: -1, at: 0.4)) == true)
    #expect(abs(c.thresholds[.tabStepMM] - 10.5) < 1e-9)
}

@Test func nearMissThenFireLoosens() {
    var c = Calibrator(thresholds: .default)
    #expect(c.record(.nearMiss(.tap(fingers: 3), .tapMaxDuration, at: 0)) == false)
    #expect(c.record(.fired(.tap(fingers: 3), at: 0.7)) == true)
    #expect(abs(c.thresholds[.tapMaxDuration] - 0.21) < 1e-9)
}

@Test func unrelatedSignalsNoChange() {
    var c = Calibrator(thresholds: .default)
    #expect(c.record(.fired(.tipTap(side: .left), at: 0)) == false)
    #expect(c.record(.fired(.tap(fingers: 3), at: 0.5)) == false)
    #expect(c.thresholds == .default)
}

@Test func outsideWindowNoChange() {
    var c = Calibrator(thresholds: .default)
    #expect(c.record(.fired(.tipTap(side: .left), at: 0)) == false)
    #expect(c.record(.fired(.tipTap(side: .right), at: 1.6)) == false)
    #expect(c.thresholds == .default)
}

@Test func tipTapNearMissThenFireLoosens() {
    var c = Calibrator(thresholds: .default)
    #expect(c.record(.nearMiss(.tipTap(side: .right), .tapMaxDuration, at: 0)) == false)
    #expect(c.record(.fired(.tipTap(side: .right), at: 0.5)) == true)
    #expect(abs(c.thresholds[.tapMaxDuration] - 0.21) < 1e-9)
}

@Test func scrubSmallThenLargeReverseWidens() {
    var c = Calibrator(thresholds: .default)
    #expect(c.record(.scrubEnded(netSteps: 1, at: 0)) == false)
    #expect(c.record(.scrubEnded(netSteps: -3, at: 0.5)) == true)
    #expect(abs(c.thresholds[.tabStepMM] - 10.5) < 1e-9)
}
