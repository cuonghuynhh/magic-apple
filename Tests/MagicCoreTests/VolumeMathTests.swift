import Testing
@testable import MagicCore

@Test func volumeRelative() {
    #expect(VolumeMath.apply(current: 0.5, deltaYMM: 57.5, heightMM: 115) == 1.0)
    #expect(VolumeMath.apply(current: 0.5, deltaYMM: -28.75, heightMM: 115) == 0.25)
    #expect(VolumeMath.apply(current: 0.9, deltaYMM: 57.5, heightMM: 115) == 1.0)
    #expect(VolumeMath.apply(current: 0.1, deltaYMM: -57.5, heightMM: 115) == 0.0)
}

@Test func bigGapUsesCoarse() {
    #expect(VolumePacer.nextKey(target: 0.7, current: 0.5) == .coarseUp)
    #expect(VolumePacer.nextKey(target: 0.3, current: 0.5) == .coarseDown)
    // medium gaps use fine keys now (coarse only at |d| >= 3/16)
    #expect(VolumePacer.nextKey(target: 0.62, current: 0.5) == .fineUp)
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
    #expect(VolumePacer.nextKey(target: 0.3, current: 0.5) == .coarseDown)
    #expect(VolumePacer.nextKey(target: 0.4, current: 0.41) == .fineDown)
}

@Test func clampsAtBounds() {
    #expect(VolumePacer.nextKey(target: 1, current: 1) == nil)
    #expect(VolumePacer.nextKey(target: 0, current: 0) == nil)
}

// MARK: - VolumeGuards

@Test func catchUpCappedAt400ms() {
    var g = VolumeGuards()
    g.end(at: 1.0)
    #expect(g.allowKey(.coarseUp, d: 0.5, at: 1.3) == true)
    #expect(g.allowKey(.coarseUp, d: 0.5, at: 1.41) == false)
}

@Test func noOppositeKeyWhileFingerMovesOneWay() {
    var g = VolumeGuards()
    g.feed(deltaY: 1.0)
    // finger moving up: no opposite-direction keys at all during the gesture
    #expect(g.allowKey(.fineDown, d: -0.02, at: 0) == false)
    #expect(g.allowKey(.coarseDown, d: -0.1, at: 0) == false)
    // same-direction key unaffected
    #expect(g.allowKey(.fineUp, d: 0.02, at: 0) == true)
    // after the gesture ends, catch-up may correct overshoot both ways
    g.end(at: 0)
    #expect(g.allowKey(.fineDown, d: -0.02, at: 0.1) == true)
}

@Test func threeTimeoutsPause() {
    var g = VolumeGuards()
    g.feed(deltaY: 1.0)
    g.noteTimeout(); g.noteTimeout(); g.noteTimeout()
    #expect(g.allowKey(.fineUp, d: 0.02, at: 0) == false)
    g.feed(deltaY: 0.5)   // next sample unpauses
    #expect(g.allowKey(.fineUp, d: 0.02, at: 0) == true)
}
