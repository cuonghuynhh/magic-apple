import Testing
@testable import MagicCore

@Test func volumeRelative() {
    #expect(VolumeMath.apply(current: 0.5, deltaYMM: 57.5, heightMM: 115) == 1.0)
    #expect(VolumeMath.apply(current: 0.5, deltaYMM: -28.75, heightMM: 115) == 0.25)
    #expect(VolumeMath.apply(current: 0.9, deltaYMM: 57.5, heightMM: 115) == 1.0)
    #expect(VolumeMath.apply(current: 0.1, deltaYMM: -57.5, heightMM: 115) == 0.0)
}

@Test func bigGapUsesCoarse() {
    #expect(VolumePacer.nextKey(target: 0.6, current: 0.2) == .coarseUp)
    #expect(VolumePacer.nextKey(target: 0.1, current: 0.5) == .coarseDown)
}

@Test func smallGapUsesFine() {
    #expect(VolumePacer.nextKey(target: 0.52, current: 0.5) == .fineUp)
    #expect(VolumePacer.nextKey(target: 0.48, current: 0.5) == .fineDown)
}

@Test func withinHalfFineIsNil() {
    #expect(VolumePacer.nextKey(target: 0.505, current: 0.5) == nil)
    #expect(VolumePacer.nextKey(target: 0.497, current: 0.5) == nil)
}

@Test func downDirections() {
    #expect(VolumePacer.nextKey(target: 0.0, current: 0.5) == .coarseDown)
    #expect(VolumePacer.nextKey(target: 0.4, current: 0.41) == .fineDown)
}

@Test func clampsAtBounds() {
    #expect(VolumePacer.nextKey(target: 1, current: 1) == nil)
    #expect(VolumePacer.nextKey(target: 0, current: 0) == nil)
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
