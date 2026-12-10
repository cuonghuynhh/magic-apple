import Foundation

/// Thermal color ramp for the Touch Bar temperatures widget.
/// Colors are computed in OKLCH (perceptually uniform) and converted to sRGB.
public struct RGB: Equatable {
    /// sRGB components in 0…1.
    public var r, g, b: Double
    public init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }

    /// WCAG relative luminance.
    public var luminance: Double {
        func lin(_ c: Double) -> Double {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    /// WCAG contrast ratio against another color.
    public func contrast(to other: RGB) -> Double {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

public enum ThermalPalette {
    /// OKLCH (L 0…1, C, H degrees) → linear sRGB (unclamped).
    private static func oklchLinear(_ L: Double, _ C: Double, _ H: Double) -> RGB {
        let hRad = H * .pi / 180
        let a = C * cos(hRad), b = C * sin(hRad)
        // OKLab → LMS (cubed)
        let l_ = L + 0.3963377774 * a + 0.2158037573 * b
        let m_ = L - 0.1055613458 * a - 0.0638541729 * b
        let s_ = L - 0.0894841775 * a - 1.2914855480 * b
        let l = l_ * l_ * l_, m = m_ * m_ * m_, s = s_ * s_ * s_
        // LMS → linear sRGB
        return RGB(r: +4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                   g: -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                   b: -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
    }

    private static func gamma(_ c: Double) -> Double {
        let g = c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055
        return min(1, max(0, g))
    }

    /// OKLCH → sRGB clamped to 0…1.
    public static func oklch(_ L: Double, _ C: Double, _ H: Double) -> RGB {
        let c = oklchLinear(L, C, H)
        return RGB(r: gamma(c.r), g: gamma(c.g), b: gamma(c.b))
    }

    /// Linear sRGB → linear Display P3 (same transfer curve as sRGB).
    public static func srgbToP3Linear(_ c: RGB) -> RGB {
        RGB(r: 0.8224621 * c.r + 0.1775380 * c.g,
            g: 0.0331941 * c.r + 0.9668058 * c.g,
            b: 0.0170827 * c.r + 0.0723974 * c.g + 0.9105199 * c.b)
    }

    /// sRGB (0…1 components) → Display P3 values, clamped.
    public static func srgbToP3(_ c: RGB) -> RGB {
        func lin(_ x: Double) -> Double {
            x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        let p = srgbToP3Linear(RGB(r: lin(c.r), g: lin(c.g), b: lin(c.b)))
        return RGB(r: gamma(p.r), g: gamma(p.g), b: gamma(p.b))
    }

    /// OKLCH → Display P3 clamped to 0…1.
    public static func oklchP3(_ L: Double, _ C: Double, _ H: Double) -> RGB {
        let p = srgbToP3Linear(oklchLinear(L, C, H))
        return RGB(r: gamma(p.r), g: gamma(p.g), b: gamma(p.b))
    }

    /// (temp, L, C, H) anchors; L/C/H interpolated linearly between
    /// neighbours (no hue wrap needed on this ramp).
    private static let anchors: [(t: Double, L: Double, C: Double, H: Double)] = [
        (45, 0.80, 0.14, 225),
        (65, 0.85, 0.12, 195),
        (73, 0.93, 0.035, 150),
        (80, 0.89, 0.12, 95),
        (90, 0.86, 0.18, 80),
        (95, 0.76, 0.19, 55),
        (100, 0.68, 0.21, 28),
    ]

    /// Chip temperature color in OKLCH terms — clamped at both ends.
    private static func chipLCH(_ t: Double) -> (Double, Double, Double) {
        if t <= anchors[0].t { return (anchors[0].L, anchors[0].C, anchors[0].H) }
        let last = anchors[anchors.count - 1]
        if t >= last.t { return (last.L, last.C, last.H) }
        for i in 0..<anchors.count - 1 where t < anchors[i + 1].t {
            let a = anchors[i], b = anchors[i + 1]
            let f = (t - a.t) / (b.t - a.t)
            return (a.L + (b.L - a.L) * f,
                    a.C + (b.C - a.C) * f,
                    a.H + (b.H - a.H) * f)
        }
        return (last.L, last.C, last.H)
    }

    /// Chip temperature color (sRGB) — clamped at both ends of the ramp.
    public static func chip(_ t: Double) -> RGB {
        let (L, C, H) = chipLCH(t)
        return oklch(L, C, H)
    }

    /// Chip temperature color in Display P3.
    public static func chipP3(_ t: Double) -> RGB {
        let (L, C, H) = chipLCH(t)
        return oklchP3(L, C, H)
    }

    /// Maps a battery temperature onto the chip ramp's domain.
    /// 30→60 and 36→90 (linear, slope 5); 36→90 and 40→100 (linear,
    /// slope 2.5); same slopes extrapolated beyond the ends.
    public static func batteryEquivalent(_ t: Double) -> Double {
        t <= 36 ? 60 + (t - 30) * 5 : 90 + (t - 36) * 2.5
    }

    public static func battery(_ t: Double) -> RGB {
        chip(batteryEquivalent(t))
    }

    public static func batteryP3(_ t: Double) -> RGB {
        chipP3(batteryEquivalent(t))
    }

    /// `count` colors at evenly spaced temperatures a…b (inclusive),
    /// for a 1.2 s color-transition keyframe animation.
    public static func keyframes(from a: Double, to b: Double,
                                 battery: Bool, count: Int = 6) -> [RGB] {
        let f = battery ? ThermalPalette.battery : ThermalPalette.chip
        guard count > 1 else { return [f(a)] }
        return (0..<count).map { i in f(a + (b - a) * Double(i) / Double(count - 1)) }
    }

    /// Same as `keyframes` but in Display P3.
    public static func keyframesP3(from a: Double, to b: Double,
                                   battery: Bool, count: Int = 6) -> [RGB] {
        let f = battery ? ThermalPalette.batteryP3 : ThermalPalette.chipP3
        guard count > 1 else { return [f(a)] }
        return (0..<count).map { i in f(a + (b - a) * Double(i) / Double(count - 1)) }
    }

    // MARK: - glow / accent constants

    public static let glowWarm = oklch(0.80, 0.15, 85)        // ≈ #EAB532
    public static let glowHot = oklch(0.66, 0.19, 30)         // ≈ #F05846
    public static let glowBatteryWarm = RGB(r: 1, g: 0x95 / 255.0, b: 0x4F / 255.0)

    /// Display P3 equivalents for rendering in a P3 color space.
    public static let glowWarmP3 = oklchP3(0.80, 0.15, 85)
    public static let glowHotP3 = oklchP3(0.66, 0.19, 30)
    public static let glowBatteryWarmP3 = srgbToP3(glowBatteryWarm)
}
