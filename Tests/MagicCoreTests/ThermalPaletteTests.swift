import Testing
@testable import MagicCore

private func hex(_ c: RGB) -> String {
    String(format: "#%02X%02X%02X",
           Int((c.r * 255).rounded()),
           Int((c.g * 255).rounded()),
           Int((c.b * 255).rounded()))
}

@Suite struct ThermalPaletteTests {
    @Test func chipAnchorHexes() {
        #expect(hex(ThermalPalette.chip(45)) == "#7DD9FC")
        #expect(hex(ThermalPalette.chip(78)) == "#F3F4E7")
        #expect(hex(ThermalPalette.chip(90)) == "#FFDD4F")
        #expect(hex(ThermalPalette.chip(101)) == "#FF7865")
    }

    @Test func chipClampsAtEnds() {
        #expect(ThermalPalette.chip(30) == ThermalPalette.chip(45))
        #expect(ThermalPalette.chip(110) == ThermalPalette.chip(100))
    }

    @Test func batteryEqualsChip() {
        #expect(ThermalPalette.battery(36) == ThermalPalette.chip(90))
        #expect(ThermalPalette.battery(40) == ThermalPalette.chip(100))
        #expect(ThermalPalette.battery(30) == ThermalPalette.chip(60))
    }

    @Test func batteryEquivalentSlopes() {
        #expect(ThermalPalette.batteryEquivalent(30) == 60)
        #expect(ThermalPalette.batteryEquivalent(36) == 90)
        #expect(ThermalPalette.batteryEquivalent(40) == 100)
        #expect(ThermalPalette.batteryEquivalent(33) == 75)
        #expect(ThermalPalette.batteryEquivalent(38) == 95)
        // extrapolated beyond both ends
        #expect(ThermalPalette.batteryEquivalent(28) == 50)
        #expect(ThermalPalette.batteryEquivalent(42) == 105)
    }

    /// Every chip color must stay ≥ 7:1 against the black bar (WCAG AAA).
    @Test func chipContrastAgainstBlack() {
        let black = RGB(r: 0, g: 0, b: 0)
        for t in stride(from: 30.0, through: 110.0, by: 1) {
            #expect(ThermalPalette.chip(t).contrast(to: black) >= 7,
                    "t=\(t)")
        }
    }

    @Test func keyframeEndpoints() {
        let ks = ThermalPalette.keyframes(from: 70, to: 92, battery: false)
        #expect(ks.count == 6)
        #expect(ks.first == ThermalPalette.chip(70))
        #expect(ks.last == ThermalPalette.chip(92))
        let bs = ThermalPalette.keyframes(from: 34, to: 38, battery: true)
        #expect(bs.first == ThermalPalette.battery(34))
        #expect(bs.last == ThermalPalette.battery(38))
    }
}
