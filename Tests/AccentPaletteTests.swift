import Foundation

enum AccentPaletteTests {
    static func run() {
        testLagoonUnchanged()
        testLagoonTableContrast()
        testPresetsMeetContrastRules()
        testSweepMeetsContrastRules()
        testHueIsKept()
        testPresetsAreDistinct()
        testArtwork()
        testStorageParsing()
        testWindowAppearanceParsing()
    }

    // MARK: Lagoon

    /// The values the app shipped with before accents could be chosen.
    private static func testLagoonUnchanged() {
        let p = JotAccentPreset.lagoon.palette
        TestSupport.expectEqual(p, JotAccentPalette.lagoon)
        TestSupport.expectEqual(JotAccentChoice.default.palette, JotAccentPalette.lagoon)
        TestSupport.expectEqual(p.fill, JotAccentShade(0x0B9CC0, 0x14A3C4, hcLight: 0x0E6F86, hcDark: 0x0E6F86))
        TestSupport.expectEqual(p.ink, JotAccentShade(0x0E6F86, 0x5FD7E6, hcLight: 0x0A5466, hcDark: 0x9BEDF5))
        TestSupport.expectEqual(p.vivid, JotAccentShade(0x1FB6D5, 0x5FD7E6, hcLight: 0x0A7F9C, hcDark: 0x8AE6F0))
        TestSupport.expectEqual(p.tintSelection, JotAccentAlpha(light: 0.10, dark: 0.10))
        TestSupport.expectEqual(p.tintHighlight, JotAccentAlpha(light: 0.22, dark: 0.32))
        TestSupport.expectEqual(p.tintFocus, JotAccentAlpha(light: 0.55, dark: 0.70))
        TestSupport.expectEqual(p.tintBar, JotAccentAlpha(light: 0.74, dark: 0.50))
        TestSupport.expectEqual(p.keySkirt, JotAccentShade(0xA9DCE7, 0x0E4F60))
        TestSupport.expectEqual(p.pillLit, JotAccentShade(0x6FDCEA, 0xA6F0F7))
        TestSupport.expectEqual(p.pillDeep, JotAccentShade(0x1499BA, 0x2CC3DC))
        TestSupport.expectEqual(p.pillGlow, JotAccentShade(0x1FB6D5, 0x3CCFE3))
        TestSupport.expectEqual(p.pillActionTop, JotAccentShade(0x1FB6D5, 0x5FD7E6))
        TestSupport.expectEqual(p.pillActionBottom, JotAccentShade(0x1499BA, 0x2CC3DC))
        TestSupport.expectEqual(p.pillRimAlpha, JotAccentAlpha(light: 0.35, dark: 0))
        TestSupport.expect(!p.changesArt, "Lagoon draws the artwork untouched")
    }

    /// Lagoon is hand-tuned and kept as shipped; it is not derived, so it is
    /// not held to every derived rule. This pins what it does reach, so a
    /// change to it is a deliberate decision. (White on Lagoon's fill is
    /// 3.2:1 light and 3.0:1 dark: enough for the bold button labels as large
    /// text, short of the 4.5:1 every derived accent reaches.)
    private static func testLagoonTableContrast() {
        let p = JotAccentPalette.lagoon
        TestSupport.expect(inkContrast(p.ink.light, dark: false, p) >= 4.5, "Lagoon ink, light")
        TestSupport.expect(inkContrast(p.ink.dark, dark: true, p) >= 4.5, "Lagoon ink, dark")
        TestSupport.expect(white(p.fill.light) >= 3.0, "Lagoon fill, light")
        TestSupport.expect(white(p.fill.dark) >= 2.9, "Lagoon fill, dark")
        TestSupport.expect(white(p.fill.hcLight) >= 4.5, "Lagoon fill, Increase Contrast")
        TestSupport.expect(barContrast(p, dark: false) >= 3.0 && barContrast(p, dark: true) >= 3.0, "Lagoon bars")
    }

    // MARK: Derived contrast

    private static func testPresetsMeetContrastRules() {
        for preset in JotAccentPreset.allCases where preset != .lagoon {
            expectGuarantees(preset.palette, preset.name)
        }
    }

    /// Arbitrary colours: every hue in 15° steps at several lightnesses and
    /// chromas, a coarse RGB grid, and the extremes.
    private static func testSweepMeetsContrastRules() {
        var bases: [JotRGB] = []
        for h in stride(from: 0.0, to: 360, by: 15) {
            for l in [0.15, 0.35, 0.55, 0.75, 0.92] {
                for c in [0.0, 0.05, 0.12, 0.25] { bases.append(JotOKLCH(l: l, c: c, h: h).rgb) }
            }
        }
        for r in stride(from: 0, through: 255, by: 51) {
            for g in stride(from: 0, through: 255, by: 51) {
                for b in stride(from: 0, through: 255, by: 51) {
                    bases.append(JotRGB(hex: UInt32(r << 16 | g << 8 | b)))
                }
            }
        }
        bases += [0x000000, 0xFFFFFF, 0xFFFF00, 0x00FFFF, 0xFF00FF, 0x1FB6D5].map(JotRGB.init(hex:))
        for base in Set(bases) {
            expectGuarantees(JotAccentPalette.derive(from: base), base.hexString)
        }
    }

    private static func expectGuarantees(_ p: JotAccentPalette, _ name: String) {
        let text = JotAccentContrast.text, high = JotAccentContrast.highText
        TestSupport.expect(white(p.fill.light) >= text, "\(name): white on fill, light \(white(p.fill.light))")
        TestSupport.expect(white(p.fill.dark) >= text, "\(name): white on fill, dark \(white(p.fill.dark))")
        TestSupport.expect(white(p.fill.hcLight) >= high && white(p.fill.hcDark) >= high,
                           "\(name): white on fill, Increase Contrast")
        TestSupport.expect(inkContrast(p.ink.light, dark: false, p) >= text, "\(name): ink, light")
        TestSupport.expect(inkContrast(p.ink.dark, dark: true, p) >= text, "\(name): ink, dark")
        TestSupport.expect(inkContrast(p.ink.hcLight, dark: false, p) >= high, "\(name): ink, light, Increase Contrast")
        TestSupport.expect(inkContrast(p.ink.hcDark, dark: true, p) >= high, "\(name): ink, dark, Increase Contrast")
        TestSupport.expect(barContrast(p, dark: false) >= JotAccentContrast.shape, "\(name): chart bars, light")
        TestSupport.expect(barContrast(p, dark: true) >= JotAccentContrast.shape, "\(name): chart bars, dark")
        for (top, bottom) in [(p.pillActionTop.light, p.pillActionBottom.light),
                              (p.pillActionTop.dark, p.pillActionBottom.dark)] {
            TestSupport.expect(white(top) >= text && white(bottom) >= text, "\(name): white on the pill's action button")
        }
    }

    // MARK: Character

    /// Darkening and lightening move lightness only: a coloured accent keeps
    /// its hue in every role that carries it.
    private static func testHueIsKept() {
        let bases = JotAccentPreset.allCases.map(\.base) + [0xFFD60A, 0x3A7BD5, 0x8B0000, 0x7FFFD4].map(JotRGB.init(hex:))
        for base in bases where base.oklch.c > 0.08 {
            let p = JotAccentPalette.derive(from: base)
            for hex in [p.fill.light, p.fill.dark, p.ink.light, p.ink.dark, p.vivid.light, p.pillDeep.light] {
                let lch = JotRGB(hex: hex).oklch
                guard lch.c > 0.03 else { continue }
                var d = abs(lch.h - base.oklch.h)
                if d > 180 { d = 360 - d }
                TestSupport.expect(d < 10, "\(base.hexString): hue moved \(d)° in \(JotRGB(hex: hex).hexString)")
            }
        }
        // An accent that already passes is used as it is.
        let deep = JotRGB(hex: 0x4A2DB7)
        TestSupport.expectEqual(JotAccentPalette.derive(from: deep).fill.light, deep.hex)
        TestSupport.expectEqual(JotAccentPalette.derive(from: deep).ink.light, deep.hex)
    }

    /// The swatches must be told apart at a glance, in both appearances.
    private static func testPresetsAreDistinct() {
        let fills = JotAccentPreset.allCases.map { ($0, $0.palette.fill) }
        for (i, a) in fills.enumerated() {
            for b in fills[(i + 1)...] {
                for dark in [false, true] {
                    let x = JotRGB(hex: dark ? a.1.dark : a.1.light).oklch
                    let y = JotRGB(hex: dark ? b.1.dark : b.1.light).oklch
                    let ax = x.c * cos(x.h * .pi / 180), bx = x.c * sin(x.h * .pi / 180)
                    let ay = y.c * cos(y.h * .pi / 180), by = y.c * sin(y.h * .pi / 180)
                    let delta = ((x.l - y.l) * (x.l - y.l) + (ax - ay) * (ax - ay) + (bx - by) * (bx - by)).squareRoot()
                    TestSupport.expect(delta > 0.08, "\(a.0.name) and \(b.0.name) are too alike (\(delta))")
                }
            }
        }
    }

    private static func testArtwork() {
        let lagoonLike = JotAccentPalette.derive(from: JotAccentPalette.lagoonBase)
        TestSupport.expectApproximatelyEqual(lagoonLike.artHueRotation, 0, accuracy: 0.05)
        TestSupport.expect(JotAccentPreset.graphite.palette.artSaturation < 0.2, "Graphite gives grey artwork")
        TestSupport.expect(JotAccentPreset.rose.palette.changesArt, "Rose recolours the artwork")
        for preset in JotAccentPreset.allCases {
            let r = preset.palette.artHueRotation
            TestSupport.expect(r > -180 && r <= 180, "\(preset.name): rotation \(r) in range")
        }
    }

    // MARK: Storage

    private static func testStorageParsing() {
        for preset in JotAccentPreset.allCases {
            TestSupport.expectEqual(JotAccentChoice(storageValue: JotAccentChoice.preset(preset).storageValue),
                                    .preset(preset))
        }
        TestSupport.expectEqual(JotAccentChoice.preset(.blue).storageValue, "blue")
        TestSupport.expectEqual(JotAccentChoice(storageValue: "Rose"), .preset(.rose))
        let custom = JotAccentChoice.custom(JotRGB(hex: 0x3A7BD5))
        TestSupport.expectEqual(custom.storageValue, "#3A7BD5")
        TestSupport.expectEqual(JotAccentChoice(storageValue: "#3A7BD5"), custom)
        TestSupport.expectEqual(JotAccentChoice(storageValue: "#3a7bd5"), custom)
        TestSupport.expectEqual(JotAccentChoice(storageValue: " 3A7BD5 "), custom)
        // Missing or unreadable falls back to Lagoon.
        for bad in [nil, "", "#", "#12345", "#1234567", "#GGGGGG", "purple", "rgb(1,2,3)", "##3A7BD5"] {
            TestSupport.expectEqual(JotAccentChoice(storageValue: bad), .preset(.lagoon))
        }
        TestSupport.expectEqual(JotAccentChoice(storageValue: "garbage").palette, JotAccentPalette.lagoon)
    }

    private static func testWindowAppearanceParsing() {
        for a in JotWindowAppearance.allCases {
            TestSupport.expectEqual(JotWindowAppearance(storageValue: a.rawValue), a)
        }
        TestSupport.expectEqual(JotWindowAppearance.allCases.map(\.title), ["System", "Light", "Dark"])
        TestSupport.expectEqual(JotWindowAppearance(storageValue: nil), .system)
        TestSupport.expectEqual(JotWindowAppearance(storageValue: "sepia"), .system)
        TestSupport.expectEqual(JotWindowAppearance.menuOrder, [.light, .dark, .system])
        TestSupport.expectEqual(JotWindowAppearance.allCases.map(\.symbol), ["display", "sun.max", "moon"])
    }

    // MARK: Helpers

    private static func white(_ hex: UInt32) -> Double { JotRGB.contrast(.white, JotRGB(hex: hex)) }

    private static func inkContrast(_ hex: UInt32, dark: Bool, _ p: JotAccentPalette) -> Double {
        JotAccentContrast.worstInk(JotRGB(hex: hex), dark: dark,
                                   washAlpha: dark ? p.tintSelection.dark : p.tintSelection.light)
    }

    private static func barContrast(_ p: JotAccentPalette, dark: Bool) -> Double {
        JotAccentContrast.worstTint(JotRGB(hex: dark ? p.ink.dark : p.ink.light),
                                    alpha: dark ? p.tintBar.dark : p.tintBar.light,
                                    on: dark ? JotAccentContrast.darkBarSurfaces : JotAccentContrast.lightBarSurfaces)
    }
}
