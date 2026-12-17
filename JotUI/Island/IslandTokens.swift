import AppKit
import SwiftUI

// Every number the island draws with (docs/DESIGN.md, "The island"), ported
// from the approved prototype (redesign v2, prototype-v5). The island is its
// own surface: always dark glass, fixed colours that never follow the
// backdrop, one teal that means "live" or "on".

enum IslandPalette {
    static func hex(_ v: UInt32, _ a: Double = 1) -> Color {
        Color(.sRGB, red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255,
              blue: Double(v & 0xff) / 255, opacity: a)
    }

    static let fg = Color.white.opacity(0.92)
    static let fg2 = Color.white.opacity(0.55)
    static let hair = Color.white.opacity(0.08)
    static let sel = Color.white.opacity(0.08)
    static let teal = hex(0x3FD0C9)
    static let toggleOn = hex(0x4EC2BD)
    /// A blocker (Accessibility or the microphone is off, keys locked).
    static let amber = hex(0xE8A33D)

    /// How open the glass is: 0 for the resting capsule, 1 from the bar up.
    static func openness(height h: CGFloat) -> Double { Double(min(max((h - 8) / 44, 0), 1)) }

    /// The tint under the glass: near-black at rest, a soft graphite once
    /// open (the glass's own blur does the rest).
    static func fill(_ o: Double) -> Color {
        Color(.sRGB, red: (10 + 12 * o) / 255, green: (10 + 12 * o) / 255, blue: (11 + 15 * o) / 255,
              opacity: 0.9 - 0.42 * o)
    }

    /// The outline: white .28 at rest (.34 hovered), .10 open.
    static func border(_ o: Double, hovered: Bool) -> Color {
        .white.opacity((hovered ? 0.34 : 0.28) * (1 - o) + 0.10 * o)
    }

    /// Reduce Transparency: solid graphite, same outline.
    static let solid = hex(0x18181B)
}

enum IslandFont {
    static func make(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight) }
    static let input = make(15)
    static let body = make(13)
    static let small = make(11)
    static let bold = make(13, .semibold)
}

/// Sizes (prototype-v5).
enum IslandMetric {
    static let width: CGFloat = 480
    static let barHeight: CGFloat = 52
    /// The chip row's room inside the glass when a chip's panel is open.
    static let chipRoom: CGFloat = 45
    /// The panel never grows past this (less on a short screen).
    static let panelCap: CGFloat = 360
    static let radius: CGFloat = 26
    static let rowRadius: CGFloat = 18
    static let chipHeight: CGFloat = 28
    /// The chips' bottom edge above the island's baseline.
    static let chipLift: CGFloat = 60
    /// The island's baseline above the work area's edge.
    static let inset: CGFloat = 5
    /// Shadow room around the open island (the window is this much larger).
    static let shadowMargin: CGFloat = 40
    /// The tallest the open island can be, before clamping to the screen.
    static let maxHeight: CGFloat = barHeight + panelCap

    static let rest = CGSize(width: 52, height: 12)
    static let hover = CGSize(width: 68, height: 18)
    static let hoverHint = CGSize(width: 64, height: 20)
    static let bars = CGSize(width: 96, height: 26)

    /// The one outline rule: a capsule until it is 52 tall, then 26.
    static func radius(_ size: CGSize) -> CGFloat { min(radius, size.height / 2, size.width / 2) }
}

/// A spring as numbers, so SwiftUI (the glass) and Core Animation (the
/// content's mask) run the very same curve.
struct IslandSpring: Equatable {
    var response: Double
    var damping: Double
    /// Reduce Motion: the shape snaps (a short ease).
    static let reduced = IslandSpring(response: 0, damping: 1)

    var animation: Animation {
        response == 0 ? .easeInOut(duration: 0.16) : .spring(response: response, dampingFraction: damping)
    }

    var stiffness: Double { pow(2 * .pi / response, 2) }
    var dampingCoefficient: Double { 4 * .pi * damping / response }
}

/// The prototype's springs and easings, one for one.
enum IslandMotion {
    /// Width (the open from rest).
    static let w = IslandSpring(response: 0.36, damping: 0.88)
    /// Height (panels, rows opening in place).
    static let h = IslandSpring(response: 0.34, damping: 0.88)
    static let close = IslandSpring(response: 0.28, damping: 0.90)
    /// The row highlight sliding.
    static let highlight = Animation.spring(response: 0.26, dampingFraction: 0.86)
    /// The segmented thumb sliding.
    static let segment = Animation.spring(response: 0.30, dampingFraction: 0.82)
    /// Content in: 200 ms on a soft ease-out, from 0.98 scale.
    static let enter = Animation.timingCurve(0.2, 0.75, 0.25, 1, duration: 0.20)
    /// Content out: 80 ms on an ease-in.
    static let leave = Animation.timingCurve(0.4, 0, 1, 1, duration: 0.08)
    /// When content arrives: once the shape has covered 55% of its way.
    static let at55: Double = 0.095
    static let chipStagger: Double = 0.02
    static let reduced = Animation.easeInOut(duration: 0.16)

    static func pick(_ a: Animation, reduce: Bool) -> Animation { reduce ? reduced : a }
    /// How long a fold takes to settle, for the window's shrink afterwards.
    static let settle: TimeInterval = 0.5
}

extension AnyTransition {
    /// The prototype's enter (fade + 0.98→1, at 55% of the shape) and leave
    /// (80 ms fade).
    static func island(delay: Double = IslandMotion.at55, dy: CGFloat = 0, reduce: Bool = false) -> AnyTransition {
        if reduce { return .opacity.animation(.easeOut(duration: 0.16)) }
        return .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.98)).combined(with: .offset(y: dy))
                .animation(IslandMotion.enter.delay(delay)),
            removal: .opacity.combined(with: .offset(y: dy == 0 ? 0 : dy)).animation(IslandMotion.leave))
    }
}
