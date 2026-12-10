import AppKit
import CoreText
import SwiftUI

// Jott design tokens. Every colour, size, radius, font and spring the window
// and setup use lives here, so the whole UI can be retuned from one file.
//
// Direction: Liquid Glass over a translucent window, one accent colour (the
// user's choice; "Lagoon", a blue-leaning aqua, by default), bubbly sizes,
// rounded type, presses that squish and spring back.

// MARK: - Colour

enum JotColor {
    /// Builds an adaptive colour. `hcLight`/`hcDark` are used under Increase Contrast.
    static func dynamic(_ light: UInt32, _ dark: UInt32, alpha: CGFloat = 1, darkAlpha: CGFloat? = nil,
                        hcLight: UInt32? = nil, hcDark: UInt32? = nil) -> Color {
        Color(nsColor: nsDynamic(light, dark, alpha: alpha, darkAlpha: darkAlpha, hcLight: hcLight, hcDark: hcDark))
    }

    static func nsDynamic(_ light: UInt32, _ dark: UInt32, alpha: CGFloat = 1, darkAlpha: CGFloat? = nil,
                          hcLight: UInt32? = nil, hcDark: UInt32? = nil) -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.aqua, .darkAqua,
                                                    .accessibilityHighContrastAqua,
                                                    .accessibilityHighContrastDarkAqua])
            let isDark = match == .darkAqua || match == .accessibilityHighContrastDarkAqua
            let value: UInt32
            switch match {
            case .darkAqua: value = dark
            case .accessibilityHighContrastAqua: value = hcLight ?? light
            case .accessibilityHighContrastDarkAqua: value = hcDark ?? dark
            default: value = light
            }
            return NSColor(srgbRed: CGFloat((value >> 16) & 0xff) / 255,
                           green: CGFloat((value >> 8) & 0xff) / 255,
                           blue: CGFloat(value & 0xff) / 255,
                           alpha: isDark ? (darkAlpha ?? alpha) : alpha)
        }
    }

    static func hex(_ v: UInt32, _ a: Double = 1) -> Color {
        Color(.sRGB, red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255,
              blue: Double(v & 0xff) / 255, opacity: a)
    }

    // MARK: The accent: one colour, the user's (Lagoon by default), three
    // roles. Every accent use goes through `fill`, `ink` or a `tint`; nothing
    // picks its own shade. The values come from `JotAccentPalette`
    // (Sources/Accent), derived from the colour chosen in Settings; reading
    // them while a view draws makes the view follow a change at once.

    /// Fill: filled shapes that carry white content or state (switches, the
    /// primary button, the active page dot, today's bar, lit meter segments, Add).
    static var fill: Color { accent.fill }
    /// Ink: glyphs and text in accent (selected sidebar icon, stat icons, the
    /// lock, links, Style-card icons, the selected segment).
    static var ink: Color { accent.ink }
    /// Sidebar lozenge, a freshly added word.
    static var tintSelection: Color { accent.tintSelection }
    /// Search match highlight.
    static var tintHighlight: Color { accent.tintHighlight }
    /// Focus outlines and accent rings.
    static var tintFocus: Color { accent.tintFocus }
    /// Past days' chart bars and completed page dots: at least 3:1 on the card
    /// and on the setup surface, yet greyer than today's `fill`.
    static var tintBar: Color { accent.tintBar }
    /// The bright accent itself. Only inside artwork-like elements (glows
    /// under the hero art, the glass check, the mini pill's spinner), never for UI.
    static var vivid: Color { accent.vivid }
    /// The accent-tinted skirt under a keycap.
    static var keySkirt: Color { accent.keySkirt }

    /// Colours for a palette, built once per change of accent.
    private struct AccentColors {
        let fill, ink, tintSelection, tintHighlight, tintFocus, tintBar, vivid, keySkirt: Color

        init(_ p: JotAccentPalette) {
            func shade(_ s: JotAccentShade, _ a: JotAccentAlpha? = nil) -> Color {
                JotColor.dynamic(s.light, s.dark, alpha: CGFloat(a?.light ?? 1), darkAlpha: a.map { CGFloat($0.dark) },
                                 hcLight: s.hcLight, hcDark: s.hcDark)
            }
            fill = shade(p.fill)
            ink = shade(p.ink)
            // Washes: the ink colour at stated opacities.
            tintSelection = shade(p.ink, p.tintSelection)
            tintHighlight = shade(p.ink, p.tintHighlight)
            tintFocus = shade(p.ink, p.tintFocus)
            tintBar = shade(p.ink, p.tintBar)
            vivid = shade(p.vivid)
            keySkirt = JotColor.dynamic(p.keySkirt.light, p.keySkirt.dark)
        }
    }

    nonisolated(unsafe) private static var cached: (palette: JotAccentPalette, colors: AccentColors)?

    private static var accent: AccentColors {
        let palette = JotAccentStore.shared.palette
        if let cached, cached.palette == palette { return cached.colors }
        let colors = AccentColors(palette)
        cached = (palette, colors)
        return colors
    }

    // MARK: Neutrals (the brand's warm white and ink; the accent is the only colour)

    /// A light veil over the whole translucent window: just enough to unify
    /// colour. Legibility is solved locally (glass cards, `jotLegible()`).
    static let scrim = dynamic(0xF8F6F2, 0x1B1A18, alpha: 0.14, darkAlpha: 0.24)
    /// Reduce Transparency fallback: the same colour, opaque.
    static let scrimSolid = dynamic(0xF8F6F2, 0x1B1A18)
    /// Hover wash on plain rows.
    static let hover = dynamic(0x2B2926, 0xFFFFFF, alpha: 0.045, darkAlpha: 0.06)
    static let hairline = dynamic(0x2B2926, 0xFFFFFF, alpha: 0.10, darkAlpha: 0.10, hcLight: 0x6E655B, hcDark: 0xA8A29A)
    static let capsule = dynamic(0x2B2926, 0xFFFFFF, alpha: 0.06, darkAlpha: 0.09)
    /// A raised control face (segmented thumb): lighter than its track in
    /// both appearances.
    static let raised = dynamic(0xFFFFFF, 0x4A4744)
    /// Switch knobs.
    static let knob = dynamic(0xFFFFFF, 0xF6F3EE)
    static let knobShadow = dynamic(0x1F1D1B, 0x000000, alpha: 0.20, darkAlpha: 0.35)
    /// Upcoming page dots: a warm grey at 3:1 on the setup surface.
    static let quiet = dynamic(0x8E877F, 0x726C65)

    // Text: the brand's ink, as explicit colours. System label colours turn
    // vibrant over the translucent window and lose contrast, these don't.
    // Increase Contrast pushes each one further.
    static let primary = dynamic(0x1F1D1B, 0xF6F3EE, hcLight: 0x000000, hcDark: 0xFFFFFF)
    static let secondary = dynamic(0x4F4943, 0xC9C3BB, hcLight: 0x2B2926, hcDark: 0xE6E1DA)
    static let tertiary = dynamic(0x6E655B, 0xA8A29A, hcLight: 0x4F4943, hcDark: 0xC9C3BB)

    static let destructive = Color(nsColor: .systemRed)

    // Surfaces: the reading area is a stable, nearly opaque warm neutral;
    // cards are one step lighter, with a hairline instead of a shadow.
    static let surface = dynamic(0xF7F6F3, 0x1C1B1A, alpha: 0.93, darkAlpha: 0.93)
    static let card = dynamic(0xFFFFFF, 0x282726)
    static let cardShadow = dynamic(0x1F1D1B, 0x000000, alpha: 0.05, darkAlpha: 0.20)
    /// Over the blurred window behind the Settings modal: a slight dim, so
    /// the card reads as in front.
    static let modalScrim = dynamic(0x1F1D1B, 0x000000, alpha: 0.10, darkAlpha: 0.32)
    /// The Settings modal's face: the reading surface, a shade lighter in
    /// Dark so the card stands off the dimmed window.
    static let modalSurface = dynamic(0xF7F6F3, 0x232221, alpha: 0.95, darkAlpha: 0.96)
    /// The Settings modal's sidebar: one step off its page, as the main
    /// window's sidebar is.
    static let modalSidebar = dynamic(0x2B2926, 0xFFFFFF, alpha: 0.04, darkAlpha: 0.035)
    /// The Settings modal's lift off the window.
    static let modalShadow = dynamic(0x1F1D1B, 0x000000, alpha: 0.22, darkAlpha: 0.55)

    // Pill family (matches Sources/FlowPill so the pill and window agree).
    static let pillBorder = hex(0x30302F)
    /// The pill's dark glass face, for small drawings of it (Settings > Look).
    static let pillFace = hex(0x1C1B1A, 0.92)

    // Keycap: warm white ceramic cap on an accent-tinted skirt (`keySkirt`).
    static let keyFace = dynamic(0xF8F6F2, 0x3A3835)
    static let keyFaceTop = dynamic(0xFFFFFF, 0x45423E)
    static let keyEdge = dynamic(0x2B2926, 0xFFFFFF, alpha: 0.12, darkAlpha: 0.12)
}

// MARK: - Type

/// One family for the whole app. Chosen after comparing on real screens:
/// see build-preview.sh `--font` and the report's comparison image.
enum JotFontFamily: String {
    case rounded, figtree
}

/// The type scale. Nothing else: every text size in the window and setup is
/// one of these.
enum JotTextSize: CGFloat {
    /// Page and setup titles, the greeting.
    case title = 34
    /// Stat numerals.
    case stat = 30
    /// Section headings ("History", "Your words"), the hold-fn line.
    case heading = 22
    /// Page subtitles, setup body, text fields.
    case large = 17
    /// Body: history text, Style examples, chips, row titles, buttons.
    case body = 15
    /// Secondary lines and subtitles.
    case secondary = 13
    case small = 12
    /// Small-caps labels, chart letters.
    case label = 11
}

enum JotFont {
    nonisolated(unsafe) static var family: JotFontFamily = .figtree

    static func make(_ size: JotTextSize, _ weight: Font.Weight = .regular) -> Font {
        font(size.rawValue, weight)
    }

    /// The fn keycap's large legend: part of the keycap artwork, outside the
    /// text scale on purpose.
    static var keycapLegendLarge: Font { font(28, .semibold) }

    private static func font(_ size: CGFloat, _ weight: Font.Weight) -> Font {
        switch family {
        case .rounded: return .system(size: size, weight: weight, design: .rounded)
        case .figtree:
            return FigtreeRegistrar.available ? .custom("Figtree", size: size).weight(weight)
                                              : .system(size: size, weight: weight, design: .rounded)
        }
    }

    static var title: Font { make(.title, .bold) }
    static var lead: Font { make(.large) }
    static var row: Font { make(.body) }
    static var rowEmphasis: Font { make(.body, .semibold) }
    static var button: Font { make(.body, .semibold) }
    static var meta: Font { make(.secondary) }
    /// Small uppercase tracked header ("TODAY", group titles).
    static var eyebrow: Font { make(.label, .bold) }

    static let greetingTracking: CGFloat = -0.5
    static let eyebrowTracking: CGFloat = 0.8
}

/// Registers the Figtree face the pill already ships (Resources/Fonts).
enum FigtreeRegistrar {
    nonisolated(unsafe) private(set) static var available = false

    static func register(from directory: URL?) {
        guard let dir = directory,
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for url in files where url.pathExtension.lowercased() == "ttf" {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        available = NSFont(name: "Figtree", size: 14) != nil
    }
}

// MARK: - Space, radius, size

enum JotMetric {
    /// Every card (week, hold-fn, Style, settings groups, the add field, the
    /// setup accessory cards) uses this one radius and this one padding.
    static let cardRadius: CGFloat = 24
    static let cardPaddingH: CGFloat = 26
    static let cardPaddingV: CGFloat = 22

    /// Minimum heights. Rows and buttons are bubbly and easy to hit.
    static let sidebarRowHeight: CGFloat = 38
    static let buttonHeight: CGFloat = 40
    /// The setup primary button; "Skip for Now" matches it.
    static let largeButtonHeight: CGFloat = 52
    /// The close button on small floating panels (the Full Disk Access helper).
    static let smallIconButton: CGFloat = 24
    /// Invisible padding around small controls so the hit area exceeds the drawing.
    static let hitSlop: CGFloat = 6

    /// Fixed: contents never widen it, so pages never shift sideways.
    static let sidebarWidth: CGFloat = 208
    static let mainMinSize = CGSize(width: 760, height: 540)
    static let mainDefaultSize = CGSize(width: 1040, height: 740)
    static let setupSize = CGSize(width: 640, height: 600)
    /// The Settings modal: its card at full size, the space it keeps from
    /// the window's edges, and its corners (the window's own).
    static let settingsCardSize = CGSize(width: 820, height: 560)
    static let settingsCardMargin: CGFloat = 32
    static let settingsCardRadius: CGFloat = 26
    /// The main window's smallest content size while Settings is up; opening
    /// Settings grows a smaller window to it.
    static let mainMinSizeWithSettings = CGSize(width: 840, height: 600)
    /// The Full Disk Access helper: its width and the app icon to drag.
    static let accessHelperWidth: CGFloat = 420
    static let accessHelperIcon: CGFloat = 60
}

// MARK: - Motion

/// One spring vocabulary. Layout and navigation glide (no wobble); presses,
/// pops and toggles get a small, quick overshoot.
enum JotMotion {
    /// Selection, chips, small state changes.
    static let snappy = Animation.spring(response: 0.3, dampingFraction: 0.86)
    /// Layout: row expand/collapse, list changes, step transitions.
    static let gentle = Animation.spring(response: 0.45, dampingFraction: 0.9)
    /// Press down: fast and firm.
    static let pressDown = Animation.spring(response: 0.16, dampingFraction: 0.9)
    /// Release / pop. Calm by default (barely any overshoot); the playful
    /// variant adds a visible bounce.
    static var pop: Animation {
        JotPlayful.enabled ? .spring(response: 0.34, dampingFraction: 0.62)
                             : .spring(response: 0.32, dampingFraction: 0.82)
    }
    /// Hover feedback: 140 ms strong ease-out.
    static let hover = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.14)
    /// What every motion collapses to under Reduce Motion: a short crossfade.
    static let reduced = Animation.easeOut(duration: 0.18)
    /// A modal arriving and leaving: quick, no overshoot.
    static let modalIn = Animation.timingCurve(0.2, 0.9, 0.3, 1, duration: 0.22)
    static let modalOut = Animation.easeIn(duration: 0.15)

    static let pressScale: CGFloat = 0.96

    static func pick(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? reduced : animation
    }
}

extension View {
    /// Applies an animation token that respects Reduce Motion.
    func jotAnimation<V: Equatable>(_ animation: Animation, value: V) -> some View {
        modifier(JotAnimationModifier(animation: animation, value: value))
    }

    /// Uppercase, tracked eyebrow label.
    func eyebrowStyle() -> some View {
        font(JotFont.eyebrow)
            .tracking(JotFont.eyebrowTracking)
            .textCase(.uppercase)
            .foregroundStyle(JotColor.secondary)
    }
}

private struct JotAnimationModifier<V: Equatable>: ViewModifier {
    let animation: Animation
    let value: V
    @Environment(\.jotReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(JotMotion.pick(animation, reduceMotion: reduceMotion), value: value)
    }
}

/// `withAnimation` that honours Reduce Motion (read from NSWorkspace so it
/// works outside a view body, e.g. in models and key handlers).
@MainActor
func withJotAnimation<R>(_ animation: Animation = JotMotion.snappy, _ body: () throws -> R) rethrows -> R {
    try withAnimation(JotMotionOverride.reduceMotion ? JotMotion.reduced : animation, body)
}

/// Lets the preview force Reduce Motion / Reduce Transparency for testing.
enum JotMotionOverride {
    nonisolated(unsafe) static var forceReduceMotion = false
    nonisolated(unsafe) static var forceReduceTransparency = false

    @MainActor static var reduceMotion: Bool {
        forceReduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
}

// MARK: - Playful extras

/// Everything decorative beyond calm, precise feedback lives behind this one
/// switch, off by default: the sloshing toggle and knob squish, the
/// stretching sidebar lozenge, symbol bounces, tilting stat tiles and pointer
/// parallax on hero art. Preview: `--playful`.
enum JotPlayful {
    nonisolated(unsafe) static var enabled = false
}

// MARK: - Haptics

/// Trackpad haptics for meaningful moments only (copy, delete, add, granted).
@MainActor
enum JotHaptics {
    static func tap() { perform(.generic) }
    static func snap() { perform(.alignment) }
    static func success() { perform(.levelChange) }

    private static func perform(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}

// MARK: - Accessibility environment

extension EnvironmentValues {
    /// System Reduce Motion OR the preview's forced override. Read this, not
    /// `accessibilityReduceMotion`, inside Jott views.
    @Entry var jotReduceMotion: Bool = false
    /// System Reduce Transparency OR the preview's override.
    @Entry var jotReduceTransparency: Bool = false
}

/// Injects the accessibility overrides at the root of every Jott window.
struct JotReduceMotionRoot: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var systemMotion
    @Environment(\.accessibilityReduceTransparency) private var systemTransparency

    func body(content: Content) -> some View {
        content
            .environment(\.jotReduceMotion, systemMotion || JotMotionOverride.forceReduceMotion)
            .environment(\.jotReduceTransparency, systemTransparency || JotMotionOverride.forceReduceTransparency)
    }
}
