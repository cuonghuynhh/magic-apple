import Testing
@testable import MagicCore

@Test func volumeRelative() {
    #expect(VolumeMath.apply(current: 0.5, deltaYMM: 57.5, heightMM: 115) == 1.0)
    #expect(VolumeMath.apply(current: 0.5, deltaYMM: -28.75, heightMM: 115) == 0.25)
    #expect(VolumeMath.apply(current: 0.9, deltaYMM: 57.5, heightMM: 115) == 1.0)
    #expect(VolumeMath.apply(current: 0.1, deltaYMM: -57.5, heightMM: 115) == 0.0)
}

@Test func bigGapUsesCoarse() {
    #expect(VolumePacer.nextMove(target: 0.62, current: 0.5) == .key(.coarseUp))
    #expect(VolumePacer.nextMove(target: 0.38, current: 0.5) == .key(.coarseDown))
}

@Test func smallGapUsesFine() {
    #expect(VolumePacer.nextMove(target: 0.52, current: 0.5) == .key(.fineUp))
    #expect(VolumePacer.nextMove(target: 0.48, current: 0.5) == .key(.fineDown))
}

@Test func withinHalfFineIsNil() {
    #expect(VolumePacer.nextMove(target: 0.505, current: 0.5) == nil)
    #expect(VolumePacer.nextMove(target: 0.497, current: 0.5) == nil)
}

@Test func downDirections() {
    #expect(VolumePacer.nextMove(target: 0.35, current: 0.5) == .jump(preset: 0.35 + 1.0 / 16, up: false))
    #expect(VolumePacer.nextMove(target: 0.4, current: 0.41) == .key(.fineDown))
}

@Test func clampsAtBounds() {
    #expect(VolumePacer.nextMove(target: 1, current: 1) == nil)
    #expect(VolumePacer.nextMove(target: 0, current: 0) == nil)
}

@Test func largeGapJumps() {
    #expect(VolumePacer.nextMove(target: 0.8, current: 0.2) == .jump(preset: 0.8 - 1.0 / 16, up: true))
    #expect(VolumePacer.nextMove(target: 0.2, current: 0.8) == .jump(preset: 0.2 + 1.0 / 16, up: false))
}

@Test func jumpPresetClamped() {
    #expect(VolumePacer.nextMove(target: 1.0, current: 0.1) == .jump(preset: 1 - 1.0 / 16, up: true))
    #expect(VolumePacer.nextMove(target: 0.0, current: 0.9) == .jump(preset: 1.0 / 16, up: false))
}

@Test func gapAtThresholdUsesKey() {
    // 0.15 - 0.0 is exactly the 0.15 literal: at threshold → key, not jump
    #expect(VolumePacer.nextMove(target: 0.15, current: 0.0) == .key(.coarseUp))
    #expect(VolumePacer.nextMove(target: 0.0, current: 0.15) == .key(.coarseDown))
    #expect(VolumePacer.nextMove(target: 0.16, current: 0.0) == .jump(preset: 0.16 - 1.0 / 16, up: true))
}

@Test func gainSlowIsBase() {
    #expect(VolumeMath.gain(speedMMPerS: 0) == 1.25)
    #expect(VolumeMath.gain(speedMMPerS: 20) == 1.25)
    #expect(VolumeMath.gain(speedMMPerS: 10, base: 2.0, max: 4.0) == 2.0)
}

@Test func gainFastIsMax() {
    #expect(VolumeMath.gain(speedMMPerS: 150) == 3.0)
    #expect(VolumeMath.gain(speedMMPerS: 500) == 3.0)
    #expect(VolumeMath.gain(speedMMPerS: 200, base: 1.0, max: 2.5) == 2.5)
}

@Test func gainMonotonic() {
    var prev = 0.0
    for s in stride(from: 0.0, through: 300.0, by: 5) {
        let g = VolumeMath.gain(speedMMPerS: s)
        #expect(g >= prev)
        prev = g
    }
}

@Test func fastFlickTravelsFurther() {
    let slow = VolumeMath.apply(current: 0.0, deltaYMM: 30, heightMM: 77,
                                sensitivity: VolumeMath.gain(speedMMPerS: 15))
    let fast = VolumeMath.apply(current: 0.0, deltaYMM: 30, heightMM: 77,
                                sensitivity: VolumeMath.gain(speedMMPerS: 300))
    #expect(fast >= 2 * slow)
}
