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
    /// OKLCH (L 0…1, C, H degrees) → sRGB clamped to 0…1.
    public static func oklch(_ L: Double, _ C: Double, _ H: Double) -> RGB {
        let hRad = H * .pi / 180
        let a = C * cos(hRad), b = C * sin(hRad)
        // OKLab → LMS (cubed)
        let l_ = L + 0.3963377774 * a + 0.2158037573 * b
        let m_ = L - 0.1055613458 * a - 0.0638541729 * b
        let s_ = L - 0.0894841775 * a - 1.2914855480 * b
        let l = l_ * l_ * l_, m = m_ * m_ * m_, s = s_ * s_ * s_
        // LMS → linear sRGB
        let lr = +4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
        let lg = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
        let lb = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        func gam(_ c: Double) -> Double {
            let g = c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055
            return min(1, max(0, g))
        }
        return RGB(r: gam(lr), g: gam(lg), b: gam(lb))
    }

    /// (temp, L, C, H) anchors; L/C/H interpolated linearly between
    /// neighbours (no hue wrap needed on this ramp).
    private static let anchors: [(t: Double, L: Double, C: Double, H: Double)] = [
        (45, 0.84, 0.10, 225),
        (65, 0.92, 0.05, 210),
        (80, 0.97, 0.012, 95),
        (90, 0.91, 0.16, 92),
        (95, 0.82, 0.16, 62),
        (100, 0.73, 0.17, 30),
    ]

    /// Chip temperature color — clamped at both ends of the ramp.
    public static func chip(_ t: Double) -> RGB {
        if t <= anchors[0].t { return oklch(anchors[0].L, anchors[0].C, anchors[0].H) }
        let last = anchors[anchors.count - 1]
        if t >= last.t { return oklch(last.L, last.C, last.H) }
        for i in 0..<anchors.count - 1 where t < anchors[i + 1].t {
            let a = anchors[i], b = anchors[i + 1]
            let f = (t - a.t) / (b.t - a.t)
            return oklch(a.L + (b.L - a.L) * f,
                         a.C + (b.C - a.C) * f,
                         a.H + (b.H - a.H) * f)
        }
        return oklch(last.L, last.C, last.H)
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

    /// `count` colors at evenly spaced temperatures a…b (inclusive),
    /// for a 1.2 s color-transition keyframe animation.
    public static func keyframes(from a: Double, to b: Double,
                                 battery: Bool, count: Int = 6) -> [RGB] {
        let f = battery ? ThermalPalette.battery : ThermalPalette.chip
        guard count > 1 else { return [f(a)] }
        return (0..<count).map { i in f(a + (b - a) * Double(i) / Double(count - 1)) }
    }

    // MARK: - glow / accent constants

    public static let glowWarm = oklch(0.80, 0.15, 85)        // ≈ #EAB532
    public static let glowHot = oklch(0.66, 0.19, 30)         // ≈ #F05846
    public static let glowBatteryWarm = RGB(r: 1, g: 0x95 / 255.0, b: 0x4F / 255.0)
}
