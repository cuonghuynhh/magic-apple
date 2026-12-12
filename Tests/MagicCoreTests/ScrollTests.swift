import Testing
@testable import MagicCore

@Suite struct ScrollSourceClassifierTests {
    /// A real wheel: discrete, never trackpad.
    @Test func discreteWheelIsMouse() {
        var c = ScrollSourceClassifier()
        #expect(c.classify(isContinuous: false, scrollPhase: 0,
                           momentumPhase: 0, trackpadTouched: true) == .mouse)
    }

    /// Magic Mouse: continuous sequence, no trackpad touch → mouse for
    /// the whole sequence including momentum.
    @Test func magicMouseSequence() {
        var c = ScrollSourceClassifier()
        #expect(c.classify(isContinuous: true, scrollPhase: 1,
                           momentumPhase: 0, trackpadTouched: false) == .mouse)
        #expect(c.classify(isContinuous: true, scrollPhase: 4,
                           momentumPhase: 0, trackpadTouched: false) == .mouse)
        #expect(c.classify(isContinuous: true, scrollPhase: 8,
                           momentumPhase: 0, trackpadTouched: false) == .mouse)
        #expect(c.classify(isContinuous: true, scrollPhase: 0,
                           momentumPhase: 1, trackpadTouched: false) == .mouse)
        #expect(c.classify(isContinuous: true, scrollPhase: 0,
                           momentumPhase: 3, trackpadTouched: false) == .mouse)
    }

    /// Trackpad: sequence decided at began while fingers are down, and
    /// stays trackpad through momentum after fingers lifted.
    @Test func trackpadSequenceKeepsSourceThroughMomentum() {
        var c = ScrollSourceClassifier()
        #expect(c.classify(isContinuous: true, scrollPhase: 1,
                           momentumPhase: 0, trackpadTouched: true) == .trackpad)
        #expect(c.classify(isContinuous: true, scrollPhase: 4,
                           momentumPhase: 0, trackpadTouched: true) == .trackpad)
        // fingers lifted during momentum
        #expect(c.classify(isContinuous: true, scrollPhase: 8,
                           momentumPhase: 0, trackpadTouched: false) == .trackpad)
        #expect(c.classify(isContinuous: true, scrollPhase: 0,
                           momentumPhase: 2, trackpadTouched: false) == .trackpad)
        #expect(c.classify(isContinuous: true, scrollPhase: 0,
                           momentumPhase: 3, trackpadTouched: false) == .trackpad)
    }

    /// The next began re-decides: a trackpad glide straight into a
    /// Magic Mouse scroll flips the classification.
    @Test func newSequenceRedecides() {
        var c = ScrollSourceClassifier()
        _ = c.classify(isContinuous: true, scrollPhase: 1,
                       momentumPhase: 0, trackpadTouched: true)
        #expect(c.classify(isContinuous: true, scrollPhase: 1,
                           momentumPhase: 0, trackpadTouched: false) == .mouse)
    }

    /// mayBegin (32) also starts a decision; changed before any began
    /// (missed it) decides fresh.
    @Test func mayBeginAndMissedBegan() {
        var c = ScrollSourceClassifier()
        #expect(c.classify(isContinuous: true, scrollPhase: 32,
                           momentumPhase: 0, trackpadTouched: true) == .trackpad)
        var d = ScrollSourceClassifier()
        #expect(d.classify(isContinuous: true, scrollPhase: 4,
                           momentumPhase: 0, trackpadTouched: false) == .mouse)
    }

    /// Continuous event with both phases 0 decides fresh per event.
    @Test func phaseZeroContinuous() {
        var c = ScrollSourceClassifier()
        #expect(c.classify(isContinuous: true, scrollPhase: 0,
                           momentumPhase: 0, trackpadTouched: false) == .mouse)
        #expect(c.classify(isContinuous: true, scrollPhase: 0,
                           momentumPhase: 0, trackpadTouched: true) == .trackpad)
    }
}

@Test func rewriteVerticalOnly() {
    let f = ScrollFields(delta1: 3, delta2: 2, fixed1: 3.5, fixed2: -2.5,
                         point1: 24, point2: 16, phase: 4, momentum: 0)
    let o = ScrollRewrite.rewrite(f, invertV: true, invertH: false)
    #expect(o.delta1 == -3 && o.fixed1 == -3.5 && o.point1 == -24)
    #expect(o.delta2 == 2 && o.fixed2 == -2.5 && o.point2 == 16)
    #expect(o.phase == 4 && o.momentum == 0)
}

@Test func rewriteHorizontalOnly() {
    let f = ScrollFields(delta1: 3, delta2: 2, fixed1: 3.5, fixed2: -2.5,
                         point1: 24, point2: 16, phase: 1, momentum: 2)
    let o = ScrollRewrite.rewrite(f, invertV: false, invertH: true)
    #expect(o.delta1 == 3 && o.fixed1 == 3.5 && o.point1 == 24)
    #expect(o.delta2 == -2 && o.fixed2 == 2.5 && o.point2 == -16)
    #expect(o.phase == 1 && o.momentum == 2)
}

@Test func rewriteBothAndNeither() {
    let f = ScrollFields(delta1: 3, delta2: 2, fixed1: 3.5, fixed2: -2.5,
                         point1: 24, point2: 16, phase: 8, momentum: 3)
    let both = ScrollRewrite.rewrite(f, invertV: true, invertH: true)
    #expect(both.point1 == -24 && both.point2 == -16 && both.delta1 == -3 && both.delta2 == -2)
    #expect(both.phase == 8 && both.momentum == 3)
    let none = ScrollRewrite.rewrite(f, invertV: false, invertH: false)
    #expect(none == f)
}
