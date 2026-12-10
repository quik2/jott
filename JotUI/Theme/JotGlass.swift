import AppKit
import SwiftUI

// Liquid Glass building blocks: the see-through window, glass with volume
// and the press reaction.

// MARK: - Window backdrop

/// Whatever is behind the window, lightly blurred (and an opaque surface for
/// windows without a sidebar). Legibility is handled per card, not by
/// fogging the window. Reduce Transparency: one solid colour.
struct JotBackdrop: View {
    /// true for windows without a sidebar (setup): the whole window is the reading surface.
    var solid = false
    @Environment(\.jotReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            if reduceTransparency {
                JotColor.scrimSolid
            } else {
                if ProcessInfo.processInfo.environment["JOT_CLEAR"] == nil { JotVisualEffect(blending: .behindWindow) }
                if solid { JotColor.surface }
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

extension EnvironmentValues {
    /// QA hook: a view drawn *inside* the window under the backdrop, standing in
    /// for "whatever app is behind Jott" so screenshots can test contrast.
    @Entry var jotBackdropUnderlay: AnyView? = nil
}

struct JotVisualEffect: NSViewRepresentable {
    var blending: NSVisualEffectView.BlendingMode
    /// Blurs what's behind enough that text never sits on readable text,
    /// while keeping its colour and shapes.
    nonisolated(unsafe) static var material: NSVisualEffectView.Material = .hudWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = JotVisualEffect.material
        v.state = .active
        v.blendingMode = blending
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.blendingMode = blending
    }
}

// MARK: - Glass with volume

extension View {
    /// A card on the reading surface, or (lifted) real Liquid Glass chrome.
    func jotGlass(radius: CGFloat = JotMetric.cardRadius, lifted: Bool = false) -> some View {
        modifier(JotVolumeGlass(shape: RoundedRectangle(cornerRadius: radius, style: .continuous), lifted: lifted))
    }

    func jotGlassCapsule(lifted: Bool = false) -> some View {
        modifier(JotVolumeGlass(shape: Capsule(), lifted: lifted))
    }

    /// Plain circle plate for small buttons.
    func jotGlassCircle() -> some View {
        background(Circle().fill(JotColor.capsule))
    }

    /// Grows the hit area without changing layout.
    func jotHitSlop(_ amount: CGFloat = JotMetric.hitSlop) -> some View {
        padding(amount).contentShape(Rectangle()).padding(-amount)
    }

    /// A feathered local scrim behind free-floating text, so the window can be
    /// see-through everywhere else.
    func jotLegible(radius: CGFloat = 28, spread: CGFloat = 18) -> some View { self }
}

struct JotVolumeGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    /// Floating chrome (toolbar control, toast) is real, untinted Liquid Glass.
    /// Everything else is a quiet neutral card on the reading surface.
    let lifted: Bool

    func body(content: Content) -> some View {
        if lifted {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(shape.fill(JotColor.card))
                .overlay(shape.strokeBorder(JotColor.hairline, lineWidth: 1).allowsHitTesting(false))
                .shadow(color: JotColor.cardShadow, radius: 6, y: 2)
        }
    }
}

/// The flat accent fill: primary button, on-toggle, toast disc.
struct JotAccentFill<S: InsettableShape>: View {
    let shape: S
    var pressed = false

    var body: some View {
        shape.fill(JotColor.fill).opacity(pressed ? 0.85 : 1)
    }
}

// MARK: - Press reaction

/// The shared "squish": scale to 0.96 on press, spring back with a little
/// overshoot on release. Reduce Motion: a quick dim instead.
struct JotBubblePress: ButtonStyle {
    var scale: CGFloat = JotMotion.pressScale

    func makeBody(configuration: Configuration) -> some View {
        BubblePressBody(configuration: configuration, scale: scale)
    }

    private struct BubblePressBody: View {
        let configuration: ButtonStyleConfiguration
        let scale: CGFloat
        @Environment(\.jotReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
                .opacity(configuration.isPressed && reduceMotion ? 0.7 : 1)
                .animation(configuration.isPressed ? JotMotion.pressDown : JotMotion.pop,
                           value: configuration.isPressed)
        }
    }
}

// MARK: - Buttons

extension View {
    /// The one primary button: flat accent capsule, white label.
    func jotPrimaryButton() -> some View {
        buttonStyle(JotPrimaryGlassStyle())
    }

    /// The setup's quiet alternative to the primary button ("Skip for Now"):
    /// same size and place, neutral face.
    func jotSetupSecondaryButton() -> some View {
        buttonStyle(JotSetupSecondaryStyle())
    }

    /// Plain buttons on a card ("Change", "Delete All…"): the same bezel and
    /// height as the pop-up buttons beside them, lighter than the card in
    /// both appearances.
    func jotSecondaryButton() -> some View {
        buttonStyle(.bordered)
            .controlSize(.large)
            .font(JotFont.button)
    }
}

/// Primary button. On hover it lifts and its glow grows; on press the glow
/// collapses, the gloss dims and the whole thing sinks.
struct JotPrimaryGlassStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PrimaryBody(configuration: configuration)
    }

    private struct PrimaryBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovered = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.jotReduceMotion) private var reduceMotion

        var body: some View {
            let pressed = configuration.isPressed
            configuration.label
                .font(JotFont.button)
                .foregroundStyle(.white)
                .padding(.horizontal, 26)
                .frame(minWidth: 160)
                .frame(height: JotMetric.largeButtonHeight)
                .background(JotAccentFill(shape: Capsule(), pressed: pressed))
                .jotHitSlop(4)
                .offset(y: pressed && !reduceMotion ? 1.5 : 0)
                .scaleEffect(pressed && !reduceMotion ? 0.97 : (hovered && JotPlayful.enabled && !reduceMotion ? 1.03 : 1))
                .opacity(isEnabled ? 1 : 0.45)
                .animation(pressed ? JotMotion.pressDown : JotMotion.pop, value: pressed)
                .animation(JotMotion.hover, value: hovered)
                .onHover { hovered = $0 }
        }
    }
}

/// Same geometry and motion as the primary button, on a neutral card face.
struct JotSetupSecondaryStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SecondaryBody(configuration: configuration)
    }

    private struct SecondaryBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovered = false
        @Environment(\.jotReduceMotion) private var reduceMotion

        var body: some View {
            let pressed = configuration.isPressed
            configuration.label
                .font(JotFont.button)
                .foregroundStyle(JotColor.primary)
                .padding(.horizontal, 26)
                .frame(minWidth: 160)
                .frame(height: JotMetric.largeButtonHeight)
                .background(Capsule().fill(JotColor.card))
                .overlay(Capsule().fill(hovered ? JotColor.hover : .clear))
                .overlay(Capsule().strokeBorder(JotColor.hairline, lineWidth: 1))
                .shadow(color: JotColor.cardShadow, radius: 6, y: 2)
                .contentShape(Capsule())
                .jotHitSlop(4)
                .offset(y: pressed && !reduceMotion ? 1.5 : 0)
                .scaleEffect(pressed && !reduceMotion ? 0.97 : 1)
                .animation(pressed ? JotMotion.pressDown : JotMotion.pop, value: pressed)
                .animation(JotMotion.hover, value: hovered)
                .onHover { hovered = $0 }
        }
    }
}
