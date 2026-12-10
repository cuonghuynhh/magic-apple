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
