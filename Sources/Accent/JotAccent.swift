import Foundation

// The accent colour: one colour, chosen by the user, from which every accent
// role in the window, the setup and the pill is derived. Pure maths (no
// AppKit, no SwiftUI), so the tests compile it. `JotAccentStore` holds the
// current choice; `JotColor` (JotUI) and `FlowPillPalette` (the pill) turn a
// palette into colours.
//
// Lagoon, the brand colour and the default, keeps its hand-tuned table
// (`JotAccentPalette.lagoon`). Every other accent, preset or custom, goes
// through `JotAccentPalette.derive(from:)`, which guarantees the contrast
// rules in `JotAccentContrast`.

// MARK: - sRGB

/// An 8-bit sRGB colour, as a 0xRRGGBB value.
struct JotRGB: Equatable, Hashable, Sendable {
    var hex: UInt32

    init(hex: UInt32) { self.hex = hex & 0xFFFFFF }

    /// Rounds 0...1 components to the nearest 8-bit value.
    init(r: Double, g: Double, b: Double) {
        func byte(_ v: Double) -> UInt32 { UInt32((min(max(v, 0), 1) * 255).rounded()) }
        hex = byte(r) << 16 | byte(g) << 8 | byte(b)
    }

    var r: Double { Double((hex >> 16) & 0xFF) / 255 }
    var g: Double { Double((hex >> 8) & 0xFF) / 255 }
    var b: Double { Double(hex & 0xFF) / 255 }

    /// "#RRGGBB".
    var hexString: String { String(format: "#%06X", hex) }

    /// Parses "#RRGGBB" or "RRGGBB" (either case). Nil for anything else.
    init?(hexString: String) {
        var s = hexString.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, s.allSatisfy(\.isHexDigit), let v = UInt32(s, radix: 16) else { return nil }
        self.init(hex: v)
    }

    // WCAG 2 relative luminance and contrast ratio.
    private static func linear(_ c: Double) -> Double {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    var luminance: Double {
        0.2126 * Self.linear(r) + 0.7152 * Self.linear(g) + 0.0722 * Self.linear(b)
    }

    static func contrast(_ a: JotRGB, _ b: JotRGB) -> Double {
        let la = a.luminance, lb = b.luminance
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// This colour at `alpha` over an opaque background (sRGB source-over, as
    /// the window server composites).
    func over(_ background: JotRGB, alpha: Double) -> JotRGB {
        JotRGB(r: r * alpha + background.r * (1 - alpha),
               g: g * alpha + background.g * (1 - alpha),
               b: b * alpha + background.b * (1 - alpha))
    }

    static let white = JotRGB(hex: 0xFFFFFF)

    // MARK: OKLCH (perceptual lightness, chroma, hue)

    var oklch: JotOKLCH {
        let lr = Self.linear(r), lg = Self.linear(g), lb = Self.linear(b)
        let l = cbrt(0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb)
        let m = cbrt(0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb)
        let s = cbrt(0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb)
        let L = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        let A = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let B = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        var h = atan2(B, A) * 180 / .pi
        if h < 0 { h += 360 }
        return JotOKLCH(l: L, c: (A * A + B * B).squareRoot(), h: h)
    }

    /// Hue in the HSV sense (0..<360) and HSV saturation (0...1): what
    /// SwiftUI's `hueRotation` and `saturation` act on.
    var hsvHue: Double {
        let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
        guard d > 0 else { return 0 }
        var h: Double
        if mx == r { h = (g - b) / d } else if mx == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
        h *= 60
        return h < 0 ? h + 360 : h
    }

    var hsvSaturation: Double {
        let mx = max(r, g, b)
        return mx == 0 ? 0 : (mx - min(r, g, b)) / mx
    }
}

struct JotOKLCH: Equatable, Sendable {
    var l: Double
    var c: Double
    var h: Double

    /// The nearest sRGB colour with this lightness and hue: chroma is reduced
    /// until the colour fits in sRGB, so the hue never shifts.
    var rgb: JotRGB {
        if let exact = Self.toRGB(l: l, c: c, h: h) { return exact }
        var lo = 0.0, hi = c
        for _ in 0..<24 {
            let mid = (lo + hi) / 2
            if Self.toRGB(l: l, c: mid, h: h) != nil { lo = mid } else { hi = mid }
        }
        return Self.toRGB(l: l, c: lo, h: h) ?? Self.clamped(l: l, c: lo, h: h)
    }

    private static func components(l: Double, c: Double, h: Double) -> (Double, Double, Double) {
        let A = c * cos(h * .pi / 180), B = c * sin(h * .pi / 180)
        let l_ = l + 0.3963377774 * A + 0.2158037573 * B
        let m_ = l - 0.1055613458 * A - 0.0638541728 * B
        let s_ = l - 0.0894841775 * A - 1.2914855480 * B
        let lc = l_ * l_ * l_, mc = m_ * m_ * m_, sc = s_ * s_ * s_
        return (4.0767416621 * lc - 3.3077115913 * mc + 0.2309699292 * sc,
                -1.2684380046 * lc + 2.6097574011 * mc - 0.3413193965 * sc,
                -0.0041960863 * lc - 0.7034186147 * mc + 1.7076147010 * sc)
    }

    private static func gamma(_ v: Double) -> Double {
        v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
    }

    private static func toRGB(l: Double, c: Double, h: Double) -> JotRGB? {
        let (r, g, b) = components(l: l, c: c, h: h)
        let eps = 1e-4
        guard (-eps...(1 + eps)).contains(r), (-eps...(1 + eps)).contains(g), (-eps...(1 + eps)).contains(b) else {
            return nil
        }
        return JotRGB(r: gamma(max(0, r)), g: gamma(max(0, g)), b: gamma(max(0, b)))
    }

    private static func clamped(l: Double, c: Double, h: Double) -> JotRGB {
        let (r, g, b) = components(l: l, c: c, h: h)
        return JotRGB(r: gamma(min(max(r, 0), 1)), g: gamma(min(max(g, 0), 1)), b: gamma(min(max(b, 0), 1)))
    }
}

// MARK: - Contrast rules

/// What every derived accent guarantees, and the surfaces it is checked on.
/// The surfaces are the opaque neutrals from `JotTheme.swift` that accent
/// text and icons sit on: card, page surface, setup surface and the raised
/// segment thumb, each also under the selection wash (the sidebar lozenge).
enum JotAccentContrast {
    /// Accent text and icons on a surface; white text on the fill.
    static let text = 4.5
    /// The same under Increase Contrast.
    static let highText = 7.0
    /// Shapes that must be seen but carry no text (chart bars, done dots).
    static let shape = 3.0

    static let lightSurfaces: [JotRGB] = [0xFFFFFF, 0xF7F6F3, 0xF8F6F2].map(JotRGB.init(hex:))
    static let darkSurfaces: [JotRGB] = [0x282726, 0x1C1B1A, 0x1B1A18, 0x4A4744].map(JotRGB.init(hex:))
    /// Where the selection wash is drawn (card and page surface; never the thumb).
    static let lightWashSurfaces: [JotRGB] = [0xFFFFFF, 0xF7F6F3].map(JotRGB.init(hex:))
    static let darkWashSurfaces: [JotRGB] = [0x282726, 0x1C1B1A].map(JotRGB.init(hex:))

    /// The card and the setup surface: where chart bars and page dots sit.
    static let lightBarSurfaces: [JotRGB] = [0xFFFFFF, 0xF8F6F2].map(JotRGB.init(hex:))
    static let darkBarSurfaces: [JotRGB] = [0x282726, 0x1B1A18].map(JotRGB.init(hex:))

    /// The lowest contrast of `ink` on the surfaces of one appearance, plain
    /// and under the selection wash (`ink` at `washAlpha` over the surface).
    static func worstInk(_ ink: JotRGB, dark: Bool, washAlpha: Double) -> Double {
        let plain = (dark ? darkSurfaces : lightSurfaces).map { JotRGB.contrast(ink, $0) }
        let washed = (dark ? darkWashSurfaces : lightWashSurfaces).map {
            JotRGB.contrast(ink, ink.over($0, alpha: washAlpha))
        }
        return (plain + washed).min() ?? 0
    }

    /// The lowest contrast of `ink` at `alpha` against the surfaces it is drawn on.
    static func worstTint(_ ink: JotRGB, alpha: Double, on surfaces: [JotRGB]) -> Double {
        surfaces.map { JotRGB.contrast(ink.over($0, alpha: alpha), $0) }.min() ?? 0
    }
}

// MARK: - Palette

/// One accent role: its value in light and dark, and under Increase Contrast.
struct JotAccentShade: Equatable, Sendable {
    var light: UInt32
    var dark: UInt32
    var hcLight: UInt32
    var hcDark: UInt32

    init(_ light: UInt32, _ dark: UInt32, hcLight: UInt32, hcDark: UInt32) {
        self.light = light; self.dark = dark; self.hcLight = hcLight; self.hcDark = hcDark
    }

    /// No separate Increase Contrast value.
    init(_ light: UInt32, _ dark: UInt32) { self.init(light, dark, hcLight: light, hcDark: dark) }
}

/// A wash: the ink colour at these opacities (light, dark).
struct JotAccentAlpha: Equatable, Sendable {
    var light: Double
    var dark: Double
}

/// Every accent role, as values. `JotColor` and `FlowPillPalette` build
/// colours from it; nothing else picks an accent shade.
struct JotAccentPalette: Equatable, Sendable {
    /// Filled shapes that carry white content (switches, primary button).
    var fill: JotAccentShade
    /// Accent text and glyphs on surfaces.
    var ink: JotAccentShade
    /// Washes of `ink`.
    var tintSelection: JotAccentAlpha
    var tintHighlight: JotAccentAlpha
    var tintFocus: JotAccentAlpha
    var tintBar: JotAccentAlpha
    /// The bright colour itself, for artwork-like elements only (glows, the
    /// mini pill, the pill's capsule). Never text.
    var vivid: JotAccentShade
    /// The tinted skirt under a keycap (window and pill).
    var keySkirt: JotAccentShade

    // The pill: jelly shapes run from `pillLit` (top) to `pillDeep`
    // (bottom); `pillRim` is `ink` at a low opacity; the glow sits under the
    // glass. The notice card's action button runs from `pillActionTop` to
    // `pillActionBottom` and carries white text.
    var pillLit: JotAccentShade
    var pillDeep: JotAccentShade
    var pillGlow: JotAccentShade
    var pillActionTop: JotAccentShade
    var pillActionBottom: JotAccentShade
    var pillRimAlpha: JotAccentAlpha

    /// Shift for bitmap artwork drawn in Lagoon (hero illustrations):
    /// degrees of hue rotation and a saturation factor. (0, 1) is no change.
    var artHueRotation: Double
    var artSaturation: Double

    var changesArt: Bool { artHueRotation != 0 || artSaturation != 1 }

    // MARK: Lagoon

    /// The brand colour, hand-tuned before accents could be chosen. These are
    /// the exact values the app shipped with; existing users see no change.
    static let lagoon = JotAccentPalette(
        fill: JotAccentShade(0x0B9CC0, 0x14A3C4, hcLight: 0x0E6F86, hcDark: 0x0E6F86),
        ink: JotAccentShade(0x0E6F86, 0x5FD7E6, hcLight: 0x0A5466, hcDark: 0x9BEDF5),
        tintSelection: JotAccentAlpha(light: 0.10, dark: 0.10),
        tintHighlight: JotAccentAlpha(light: 0.22, dark: 0.32),
        tintFocus: JotAccentAlpha(light: 0.55, dark: 0.70),
        tintBar: JotAccentAlpha(light: 0.74, dark: 0.50),
        vivid: JotAccentShade(0x1FB6D5, 0x5FD7E6, hcLight: 0x0A7F9C, hcDark: 0x8AE6F0),
        keySkirt: JotAccentShade(0xA9DCE7, 0x0E4F60),
        pillLit: JotAccentShade(0x6FDCEA, 0xA6F0F7),
        pillDeep: JotAccentShade(0x1499BA, 0x2CC3DC),
        pillGlow: JotAccentShade(0x1FB6D5, 0x3CCFE3),
        pillActionTop: JotAccentShade(0x1FB6D5, 0x5FD7E6),
        pillActionBottom: JotAccentShade(0x1499BA, 0x2CC3DC),
        pillRimAlpha: JotAccentAlpha(light: 0.35, dark: 0),
        artHueRotation: 0,
        artSaturation: 1)

    /// The base Lagoon colour; artwork is drawn in it.
    static let lagoonBase = JotRGB(hex: 0x1FB6D5)

    // MARK: Derivation

    /// Every role from one colour. The hue is kept; lightness (and chroma
    /// where sRGB runs out) moves only as far as each role's contrast rule
    /// needs:
    /// - fill: darkened until white text on it reaches 4.5:1 (7:1 under
    ///   Increase Contrast); in dark mode the lightest such shade.
    /// - ink: darkened (light) or lightened (dark) until it reaches 4.5:1 on
    ///   every surface it sits on, also under the selection wash (7:1 under
    ///   Increase Contrast).
    /// - tints: `ink` at Lagoon's opacities; the chart bar's is raised if
    ///   needed so bars reach 3:1 on the card and setup surface.
    /// - vivid, key skirt and the pill's shades: fixed lightness steps from
    ///   the base, as Lagoon's are.
    static func derive(from base: JotRGB) -> JotAccentPalette {
        let lch = base.oklch
        let white = JotRGB.white

        func whiteOK(_ ratio: Double) -> (JotRGB) -> Bool { { JotRGB.contrast(white, $0) >= ratio } }

        let fillLight = adjust(base, darker: true, until: whiteOK(JotAccentContrast.text))
        // Dark mode: the lightest shade of the hue that white text still reads on.
        let fillDark = lightest(lch, atMost: whiteOK(JotAccentContrast.text)) ?? fillLight
        let fillHigh = adjust(fillLight, darker: true, until: whiteOK(JotAccentContrast.highText))

        let wash = lagoon.tintSelection
        func inkOK(_ dark: Bool, _ ratio: Double, _ alpha: Double) -> (JotRGB) -> Bool {
            { JotAccentContrast.worstInk($0, dark: dark, washAlpha: alpha) >= ratio }
        }
        let inkLight = adjust(base, darker: true,
                              until: inkOK(false, JotAccentContrast.text, wash.light))
        let inkDark = adjust(base, darker: false,
                             until: inkOK(true, JotAccentContrast.text, wash.dark))
        let inkHighLight = adjust(inkLight, darker: true,
                                  until: inkOK(false, JotAccentContrast.highText, wash.light))
        let inkHighDark = adjust(inkDark, darker: false,
                                 until: inkOK(true, JotAccentContrast.highText, wash.dark))

        func barAlpha(_ ink: JotRGB, start: Double, surfaces: [JotRGB]) -> Double {
            var a = start
            while a < 1, JotAccentContrast.worstTint(ink, alpha: a, on: surfaces) < JotAccentContrast.shape {
                a = min(1, ((a + 0.02) * 100).rounded() / 100)
            }
            return a
        }
        let bar = JotAccentAlpha(light: barAlpha(inkLight, start: lagoon.tintBar.light,
                                                 surfaces: JotAccentContrast.lightBarSurfaces),
                                 dark: barAlpha(inkDark, start: lagoon.tintBar.dark,
                                                surfaces: JotAccentContrast.darkBarSurfaces))

        // The bright colour: the base itself, kept within a range of
        // lightness so glows stay visible; in dark mode the dark ink, as
        // Lagoon's is.
        let vividLight = JotOKLCH(l: min(max(lch.l, 0.45), 0.80), c: lch.c, h: lch.h).rgb
        let vividLCH = vividLight.oklch
        let darkLCH = inkDark.oklch

        func step(_ c: JotOKLCH, dl: Double, chroma: Double = 1) -> JotRGB {
            JotOKLCH(l: min(max(c.l + dl, 0), 0.97), c: c.c * chroma, h: c.h).rgb
        }
        let skirt = JotAccentShade(JotOKLCH(l: 0.87, c: lch.c * 0.52, h: lch.h).rgb.hex,
                                   JotOKLCH(l: 0.41, c: lch.c * 0.60, h: lch.h).rgb.hex)
        let lit = JotAccentShade(step(vividLCH, dl: 0.12, chroma: 0.85).hex, step(darkLCH, dl: 0.09, chroma: 0.8).hex)
        let deep = JotAccentShade(step(vividLCH, dl: -0.09).hex, step(darkLCH, dl: -0.07).hex)
        let glow = JotAccentShade(vividLight.hex, step(darkLCH, dl: -0.035).hex)
        // The action button carries white text, so it is built from the fill.
        let actionBottomLight = adjust(step(fillLight.oklch, dl: -0.04), darker: true, until: whiteOK(JotAccentContrast.text))
        let actionBottomDark = adjust(step(fillDark.oklch, dl: -0.04), darker: true, until: whiteOK(JotAccentContrast.text))

        // Artwork: rotate from Lagoon's hue to this one, and scale saturation
        // so a grey accent gives grey artwork.
        var rotation = base.hsvHue - lagoonBase.hsvHue
        if rotation > 180 { rotation -= 360 } else if rotation <= -180 { rotation += 360 }
        let saturation = min(1.2, base.hsvSaturation / lagoonBase.hsvSaturation)

        return JotAccentPalette(
            fill: JotAccentShade(fillLight.hex, fillDark.hex, hcLight: fillHigh.hex, hcDark: fillHigh.hex),
            ink: JotAccentShade(inkLight.hex, inkDark.hex, hcLight: inkHighLight.hex, hcDark: inkHighDark.hex),
            tintSelection: lagoon.tintSelection,
            tintHighlight: lagoon.tintHighlight,
            tintFocus: lagoon.tintFocus,
            tintBar: bar,
            vivid: JotAccentShade(vividLight.hex, inkDark.hex, hcLight: inkLight.hex, hcDark: inkHighDark.hex),
            keySkirt: skirt,
            pillLit: lit,
            pillDeep: deep,
            pillGlow: glow,
            pillActionTop: JotAccentShade(fillLight.hex, fillDark.hex),
            pillActionBottom: JotAccentShade(actionBottomLight.hex, actionBottomDark.hex),
            pillRimAlpha: lagoon.pillRimAlpha,
            artHueRotation: (rotation * 10).rounded() / 10,
            artSaturation: (saturation * 100).rounded() / 100)
    }

    /// Moves `color` darker or lighter in OKLCH lightness (hue kept) until
    /// `ok` holds for the 8-bit result. Returns `color` itself if it already
    /// holds. Pure black and white always end the search.
    static func adjust(_ color: JotRGB, darker: Bool, until ok: (JotRGB) -> Bool) -> JotRGB {
        if ok(color) { return color }
        let start = color.oklch
        // Binary search for the smallest change of lightness that passes...
        var lo = 0.0, hi = darker ? start.l : 1 - start.l
        func candidate(_ d: Double) -> JotRGB {
            JotOKLCH(l: darker ? start.l - d : start.l + d, c: start.c, h: start.h).rgb
        }
        for _ in 0..<30 {
            let mid = (lo + hi) / 2
            if ok(candidate(mid)) { hi = mid } else { lo = mid }
        }
        // ...then make sure the rounded colour passes, stepping on if not.
        var d = hi
        var out = candidate(d)
        while !ok(out) {
            d += 0.002
            if d >= (darker ? start.l : 1 - start.l) { return darker ? JotRGB(hex: 0) : JotRGB.white }
            out = candidate(d)
        }
        return out
    }

    /// The lightest colour with this hue and chroma for which `ok` holds.
    static func lightest(_ lch: JotOKLCH, atMost ok: (JotRGB) -> Bool) -> JotRGB? {
        var lo = 0.0, hi = 1.0
        guard ok(JotOKLCH(l: 0, c: lch.c, h: lch.h).rgb) else { return nil }
        for _ in 0..<30 {
            let mid = (lo + hi) / 2
            if ok(JotOKLCH(l: mid, c: lch.c, h: lch.h).rgb) { lo = mid } else { hi = mid }
        }
        var l = lo
        var out = JotOKLCH(l: l, c: lch.c, h: lch.h).rgb
        while !ok(out), l > 0 {
            l -= 0.002
            out = JotOKLCH(l: max(l, 0), c: lch.c, h: lch.h).rgb
        }
        return out
    }
}

// MARK: - Choices

/// The curated accents. Lagoon first (the brand colour and the default).
/// Each base is the colour as the user sees it in the swatch; the roles are
/// derived from it.
enum JotAccentPreset: String, CaseIterable, Identifiable, Sendable {
    case lagoon, blue, indigo, rose, coral, amber, green, graphite

    var id: String { rawValue }

    var name: String {
        switch self {
        case .lagoon: return "Lagoon"
        case .blue: return "Blue"
        case .indigo: return "Indigo"
        case .rose: return "Rose"
        case .coral: return "Coral"
        case .amber: return "Amber"
        case .green: return "Green"
        case .graphite: return "Graphite"
        }
    }

    var base: JotRGB {
        switch self {
        case .lagoon: return JotAccentPalette.lagoonBase
        case .blue: return JotRGB(hex: 0x2F7CF6)
        case .indigo: return JotRGB(hex: 0x6E5CE6)
        case .rose: return JotRGB(hex: 0xE5508A)
        case .coral: return JotRGB(hex: 0xF0643C)
        case .amber: return JotRGB(hex: 0xF0A01E)
        case .green: return JotRGB(hex: 0x2EAE6A)
        case .graphite: return JotRGB(hex: 0x66625D)
        }
    }

    var palette: JotAccentPalette {
        self == .lagoon ? .lagoon : .derive(from: base)
    }
}

/// What the user picked: a preset, or any colour from the colour picker.
enum JotAccentChoice: Equatable, Hashable, Sendable {
    case preset(JotAccentPreset)
    case custom(JotRGB)

    static let `default` = JotAccentChoice.preset(.lagoon)

    /// The stored form (UserDefaults `accent_color`): a preset's name
    /// ("lagoon", "blue", ...) or a custom colour as "#RRGGBB".
    var storageValue: String {
        switch self {
        case .preset(let p): return p.rawValue
        case .custom(let rgb): return rgb.hexString
        }
    }

    /// Anything missing or unreadable is Lagoon.
    init(storageValue: String?) {
        guard let value = storageValue?.trimmingCharacters(in: .whitespaces).lowercased() else {
            self = .default
            return
        }
        if let preset = JotAccentPreset(rawValue: value) {
            self = .preset(preset)
        } else if let rgb = JotRGB(hexString: value) {
            self = .custom(rgb)
        } else {
            self = .default
        }
    }

    var base: JotRGB {
        switch self {
        case .preset(let p): return p.base
        case .custom(let rgb): return rgb
        }
    }

    var palette: JotAccentPalette {
        switch self {
        case .preset(let p): return p.palette
        case .custom(let rgb): return .derive(from: rgb)
        }
    }

    /// For VoiceOver and tooltips.
    var name: String {
        switch self {
        case .preset(let p): return p.name
        case .custom: return "Custom colour"
        }
    }
}
