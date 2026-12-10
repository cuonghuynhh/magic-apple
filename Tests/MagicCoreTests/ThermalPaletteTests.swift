import Testing
@testable import MagicCore

private func hex(_ c: RGB) -> String {
    String(format: "#%02X%02X%02X",
           Int((c.r * 255).rounded()),
           Int((c.g * 255).rounded()),
           Int((c.b * 255).rounded()))
}

@Suite struct ThermalPaletteTests {
    /// Expected 8-bit hex (±1/255 per channel) for the vivid ramp.
    private func expectHex(_ c: RGB, _ want: String, _ label: String) {
        let got = hex(c)
        func byte(_ s: String, _ i: Int) -> Int {
            Int(s.dropFirst().dropFirst(i * 2).prefix(2), radix: 16)!
        }
        #expect(abs(byte(got, 0) - byte(want, 0)) <= 1
             && abs(byte(got, 1) - byte(want, 1)) <= 1
             && abs(byte(got, 2) - byte(want, 2)) <= 1,
                "\(label): got \(got), want \(want)")
    }

    @Test func chipAnchorHexes() {
        expectHex(ThermalPalette.chip(45), "#7DD9FC", "chip45")
        expectHex(ThermalPalette.chip(78), "#F3F4E7", "chip78")
        expectHex(ThermalPalette.chip(90), "#FFDD4F", "chip90")
        expectHex(ThermalPalette.chip(101), "#FF7865", "chip101")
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

    /// For in-gamut colors, oklchP3 must equal the sRGB result converted
    /// through srgbToP3 within 1/255 per channel.
    @Test func p3MatchesSrgbPathInGamut() {
        let a = ThermalPalette.oklchP3(0.89, 0.12, 95)
        let b = ThermalPalette.srgbToP3(ThermalPalette.oklch(0.89, 0.12, 95))
        for (x, y) in [(a.r, b.r), (a.g, b.g), (a.b, b.b)] {
            #expect(abs(x - y) < 1.5 / 255)
        }
    }

    /// An OKLCH color outside the sRGB gamut is still representable in P3:
    /// the sRGB path clamps a channel while the P3 path does not.
    @Test func p3KeepsOutOfSrgbChroma() {
        // saturated blue: linear sRGB b ≈ 1.09 clamps to 1; in P3 it fits.
        let s = ThermalPalette.oklch(0.5, 0.30, 270)
        let p = ThermalPalette.oklchP3(0.5, 0.30, 270)
        #expect(s.b == 1)
        #expect(p.b > 0 && p.b < 1)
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
