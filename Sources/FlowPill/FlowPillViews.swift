import AppKit
import CoreText
import SwiftUI

// SwiftUI views for the Jott pill. They read only `FlowPillModel`, so they
// can be rendered by the snapshot tool and driven by the preview app.
//
// Look: one Liquid Glass capsule (macOS 26 `glassEffect`) with accent life
// inside it. A soft accent glow sits *under* the glass, so the glass itself
// picks up the colour like the frosted core of the app icon. No grey shadows,
// no white borders, one hue.

// MARK: - Tokens

enum FlowPillPalette {
    /// Adaptive sRGB colour (light, dark).
    static func adaptive(_ light: UInt32, _ dark: UInt32, alpha: CGFloat = 1, darkAlpha: CGFloat? = nil) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let v = isDark ? dark : light
            return NSColor(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255,
                           blue: CGFloat(v & 0xff) / 255, alpha: isDark ? (darkAlpha ?? alpha) : alpha)
        })
    }

    // The accent (the user's colour; Lagoon by default), from the shared
    // palette in Sources/Accent. Read while the pill draws, so it follows a
    // change in Settings at once.

    /// The accent, the one colour.
    static var accent: Color { accentColors.vivid }
    /// Upper, lit side of an accent jelly shape.
    static var accentLit: Color { accentColors.lit }
    /// Lower, deep side of an accent jelly shape (keeps beads crisp on white glass).
    static var accentDeep: Color { accentColors.deep }
    /// Edge of a bead on light glass (the accent's ink).
    static var accentRim: Color { accentColors.rim }
    /// The glow under the glass.
    static var glow: Color { accentColors.glow }
    /// The notice card's action button, top to bottom (it carries white text).
    static var actionTop: Color { accentColors.actionTop }
    static var actionBottom: Color { accentColors.actionBottom }
    /// Keycap skirt, matching the main window's.
    static var keySkirt: Color { accentColors.keySkirt }

    private struct AccentColors {
        let vivid, lit, deep, rim, glow, actionTop, actionBottom, keySkirt: Color

        init(_ p: JotAccentPalette) {
            func pair(_ s: JotAccentShade) -> Color { FlowPillPalette.adaptive(s.light, s.dark) }
            vivid = pair(p.vivid)
            lit = pair(p.pillLit)
            deep = pair(p.pillDeep)
            rim = FlowPillPalette.adaptive(p.ink.light, p.ink.dark, alpha: CGFloat(p.pillRimAlpha.light),
                                           darkAlpha: CGFloat(p.pillRimAlpha.dark))
            glow = pair(p.pillGlow)
            actionTop = pair(p.pillActionTop)
            actionBottom = pair(p.pillActionBottom)
            keySkirt = pair(p.keySkirt)
        }
    }

    nonisolated(unsafe) private static var cached: (palette: JotAccentPalette, colors: AccentColors)?

    private static var accentColors: AccentColors {
        let palette = JotAccentStore.shared.palette
        if let cached, cached.palette == palette { return cached.colors }
        let colors = AccentColors(palette)
        cached = (palette, colors)
        return colors
    }

    /// Brand neutrals for the Reduce Transparency fallback and quiet fills.
    static let solidFill = adaptive(0xF8F6F2, 0x232220)
    /// The dark base the pill's clear glass sits on. Regular Liquid Glass picks
    /// a light or a dark look from whatever it samples behind it, and flips
    /// between them on its own: over a bright window, or a backdrop left stale
    /// by a Space switch, the pill turned white. Clear glass on this base looks
    /// the same over anything.
    static let glassBase = adaptive(0x1C1B1A, 0x1C1B1A, alpha: 0.6)
    static let hairline = adaptive(0x2B2926, 0xFFFFFF, alpha: 0.12, darkAlpha: 0.14)
    static let quietFill = adaptive(0x2B2926, 0xFFFFFF, alpha: 0.07, darkAlpha: 0.10)
    static let quietFillHover = adaptive(0x2B2926, 0xFFFFFF, alpha: 0.13, darkAlpha: 0.17)
    static let ink = adaptive(0x2B2926, 0xF4F1EC)
    static let quietInk = adaptive(0x6E655B, 0xA8A29A)

    /// Keycap, matching the main window's: warm ceramic face on an accent-tinted skirt.
    static let keyFace = adaptive(0xFFFFFF, 0x45423E)
    static let keyInk = adaptive(0x2B2926, 0xF4F1EC)
}

/// One spring vocabulary, shared with the main window (JotUI `JotMotion`).
enum FlowPillMotion {
    /// The shape change between states: fast and without overshoot, so the
    /// pill is there the moment the key goes down.
    static let morph = Animation.spring(response: 0.2, dampingFraction: 0.92)
    /// Shrinking back to rest: the same, a touch calmer.
    static let settle = Animation.spring(response: 0.24, dampingFraction: 1)
    /// Press down: fast and firm.
    static let pressDown = Animation.spring(response: 0.16, dampingFraction: 0.9)
    /// Release: a pop with overshoot.
    static let pop = Animation.spring(response: 0.24, dampingFraction: 0.85)
    /// Hover feedback: 140 ms strong ease-out.
    static let hover = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.14)
    /// Everything collapses to this under Reduce Motion: a short crossfade.
    static let reduced = Animation.easeOut(duration: 0.18)

    static let pressScale: CGFloat = 0.9

    static func pick(_ a: Animation, reduce: Bool) -> Animation { reduce ? reduced : a }

    /// Growing states pop; returning to rest settles.
    static func shape(to state: FlowPillState, reduce: Bool) -> Animation {
        if reduce { return reduced }
        return state == .resting || state == .hidden ? settle : morph
    }
}

/// Figtree (SIL OFL) bundled under Contents/Resources/Fonts, the same face as
/// the main window. Falls back to SF Pro Rounded when the file is missing.
enum FlowPillFonts {
    private static var registered = false

    static func registerBundled(from directory: URL? = nil) {
        guard !registered else { return }
        registered = true
        // In the app, AppDelegate registers Figtree once at launch (for the
        // Jott window too); the pill tools still register it here.
        guard !hasFigtree else { return }
        guard let dir = directory ?? Bundle.main.resourceURL?.appendingPathComponent("Fonts"),
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for url in files where url.pathExtension.lowercased() == "ttf" {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    static var hasFigtree: Bool { NSFont(name: "Figtree", size: 15) != nil }

    static func body(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        hasFigtree ? Font.custom("Figtree", size: size).weight(weight)
                   : Font.system(size: size, weight: weight, design: .rounded)
    }
}

/// Reads Reduce Motion / Reduce Transparency, letting the model override them.
private struct FlowPillAccessibility {
    var reduceMotion: Bool
    var reduceTransparency: Bool
}

private extension View {
    func flowPillAnimation<V: Equatable>(_ a: Animation, reduce: Bool, value: V) -> some View {
        animation(FlowPillMotion.pick(a, reduce: reduce), value: value)
    }
}

// MARK: - Glass

/// Clear Liquid Glass on a dark base in `shape` on macOS 26 (always dark,
/// see `FlowPillPalette.glassBase`); a frosted material before that; a solid
/// warm surface under Reduce Transparency.
struct FlowPillGlass<S: InsettableShape>: ViewModifier {
    var shape: S
    var reduceTransparency: Bool
    var interactive = false

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(shape.fill(FlowPillPalette.solidFill))
                .overlay(shape.strokeBorder(FlowPillPalette.hairline, lineWidth: 1))
        } else if #available(macOS 26.0, *) {
            content
                .background(shape.fill(FlowPillPalette.glassBase))
                .glassEffect(Glass.clear.interactive(interactive), in: shape)
        } else {
            content
                .background(shape.fill(.regularMaterial))
                .overlay(shape.strokeBorder(FlowPillPalette.hairline, lineWidth: 0.5))
        }
    }
}

/// Groups the pill, tooltip and card so their glass shares one sampling pass
/// and blends as one material (macOS 26).
private struct FlowPillGlassGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 6) { content }
        } else {
            content
        }
    }
}

// MARK: - Root

/// Fills the 512 x 614 window. The pill sits in a fixed column at the
/// window's bottom edge (or top edge for the top spots), `pillInset` from it;
/// the tooltip or notice stacks on the side toward the screen's middle. The
/// column is centred, or against the left or right edge for the side spots,
/// and the cards line up with it so they grow into the screen.
struct FlowPillRootView: View {
    @ObservedObject var model: FlowPillModel
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency

    nonisolated static let coordinateSpace = "flowpill"

    private var access: FlowPillAccessibility {
        FlowPillAccessibility(reduceMotion: model.reduceMotionOverride ?? systemReduceMotion,
                              reduceTransparency: model.reduceTransparencyOverride ?? systemReduceTransparency)
    }

    var body: some View {
        let a = access
        let top = model.position.isTop
        let column: HorizontalAlignment = switch model.position.column {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
        FlowPillGlassGroup {
            VStack(alignment: column, spacing: 0) {
                if top {
                    pill(a)
                    accessory(a, top: true)
                    Spacer(minLength: 0)
                } else {
                    Spacer(minLength: 0)
                    accessory(a, top: false)
                    pill(a)
                }
            }
            .padding(top ? .top : .bottom, FlowPillGeometry.pillInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: Alignment(horizontal: column, vertical: top ? .top : .bottom))
        }
        .coordinateSpace(name: Self.coordinateSpace)
        .flowPillAnimation(FlowPillMotion.morph, reduce: a.reduceMotion, value: model.notice?.id)
        .flowPillAnimation(FlowPillMotion.pop, reduce: a.reduceMotion, value: model.tooltip)
        .flowPillAnimation(FlowPillMotion.pop, reduce: a.reduceMotion, value: model.hint)
        .opacity(model.isInvisible ? 0 : 1)
        .animation(.easeInOut(duration: 0.2), value: model.isInvisible)
        // The pill is dark glass whatever the system, Jott's window setting
        // or the app behind it (the panel is dark too, FlowPillController).
        .environment(\.colorScheme, .dark)
    }

    /// The pill in its fixed column, so every state shares one centre line.
    private func pill(_ a: FlowPillAccessibility) -> some View {
        FlowPillView(model: model, access: a)
            .frame(width: FlowPillGeometry.columnWidth)
    }

    @ViewBuilder private func accessory(_ a: FlowPillAccessibility, top: Bool) -> some View {
        let edge: Edge.Set = top ? .top : .bottom
        let anchor: UnitPoint = top ? .top : .bottom
        if let notice = model.notice {
            FlowPillNoticeCard(model: model, notice: notice, access: a)
                // Read here, above the card: a preference set by a view's own
                // background never reached a handler on that same view, so the
                // card had no clickable area and clicks fell through to the app
                // behind. Only meaningful while `model.notice` is set.
                .onPreferenceChange(FlowPillNoticePartsKey.self) { model.noticeParts = $0 }
                .padding(edge, FlowPillGeometry.noticeGap)
                .transition(a.reduceMotion ? .opacity : .asymmetric(
                    insertion: .scale(scale: 0.35, anchor: anchor).combined(with: .opacity),
                    removal: .scale(scale: 0.6, anchor: anchor).combined(with: .opacity)))
        } else if let tip = model.hint ?? model.tooltip {
            FlowPillTooltipView(tooltip: tip, access: a)
                .padding(edge, FlowPillGeometry.tooltipGap)
                .transition(a.reduceMotion ? .opacity
                                           : .scale(scale: 0.7, anchor: anchor).combined(with: .opacity))
        }
    }
}

// MARK: - Pill

/// How the pill's content arrives and leaves: it opens outward from the
/// centre line as the capsule widens, so the bars grow out of the pill
/// instead of appearing on top of it.
private struct FlowPillSpread: ViewModifier {
    let x: CGFloat
    let y: CGFloat
    let opacity: Double

    static let shown = FlowPillSpread(x: 1, y: 1, opacity: 1)
    static let folded = FlowPillSpread(x: 0.4, y: 0.25, opacity: 0)
    /// Reduce Motion: a fade only.
    static let faded = FlowPillSpread(x: 1, y: 1, opacity: 0)

    func body(content: Content) -> some View {
        content.scaleEffect(x: x, y: y).opacity(opacity)
    }
}

/// The pill's content layers. Every layer is always in the view tree and is
/// shown or hidden with `FlowPillSpread`; none is ever inserted or removed.
/// SwiftUI does not carry a view that is arriving or leaving along with its
/// container's shape animation: it pins it to the corner of a frame that is
/// moving, so content swapped in or out while the capsule changed size slid
/// toward the bottom right (most visibly the bars as the pill closed to rest).
/// A layer that stays put is animated with the capsule and stays centred.
private enum FlowPillContent: CaseIterable {
    case beads, handsFree, success, error, warmingUp, unavailable

    init?(_ state: FlowPillState) {
        switch state {
        case .hidden, .resting, .ready: return nil
        case .initializing, .listening, .processing: self = .beads
        case .handsFree: self = .handsFree
        case .success: self = .success
        case .error: self = .error
        case .warmingUp: self = .warmingUp
        case .unavailable: self = .unavailable
        }
    }

    /// The layer's own fixed size: the size of the pill it belongs to.
    var size: CGSize {
        switch self {
        case .beads: return FlowPillState.listening.size
        case .handsFree: return FlowPillState.handsFree.size
        case .success: return FlowPillState.success.size
        case .error: return FlowPillState.error.size
        case .warmingUp: return FlowPillState.warmingUp.size
        case .unavailable: return FlowPillState.unavailable.size
        }
    }
}

struct FlowPillView: View {
    @ObservedObject var model: FlowPillModel
    fileprivate let access: FlowPillAccessibility

    @State private var pressed = false
    @State private var shake: Double = 1
    /// The last bead state shown, so the bars keep their look while they fold away.
    @State private var lastBeadState: FlowPillState = .listening

    var body: some View {
        let state = model.pillState
        let size = state.size
        let shape = Capsule(style: .continuous)

        ZStack {
            FlowPillGlow(state: state, level: model.level, size: size, hidden: access.reduceTransparency)
            ZStack {
                ForEach(FlowPillContent.allCases, id: \.self) { kind in
                    let shown = FlowPillContent(state) == kind
                    content(kind, state: state, shown: shown)
                        .frame(width: kind.size.width, height: kind.size.height)
                        .modifier(shown ? FlowPillSpread.shown
                                        : access.reduceMotion ? FlowPillSpread.faded : FlowPillSpread.folded)
                        .allowsHitTesting(shown)
                        .accessibilityHidden(!shown)
                }
            }
            .frame(width: size.width, height: size.height)
            .modifier(FlowPillGlass(shape: shape, reduceTransparency: access.reduceTransparency,
                                    interactive: state == .ready))
            .contentShape(shape)
        }
        .scaleEffect(pressed ? FlowPillMotion.pressScale : 1, anchor: model.position.isTop ? .top : .bottom)
        .modifier(FlowPillShake(progress: shake))
        // At rest the pill is tiny, so the click target reaches well past it.
        // While dictating, only the buttons inside take clicks.
        .contentShape(state.isIdle ? AnyShape(Rectangle().inset(by: -16)) : AnyShape(shape))
        .gesture(pressGesture(state), including: state.isIdle ? .all : .subviews)
        .animation(FlowPillMotion.shape(to: state, reduce: access.reduceMotion), value: state)
        .onChange(of: state) { _, new in
            if FlowPillContent(new) == .beads { lastBeadState = new }
            guard new == .error, !access.reduceMotion, model.fixedTime == nil else { return }
            shake = 0
            withAnimation(.easeOut(duration: 0.55)) { shake = 1 }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel(state))
        .accessibilityAddTraits(state == .ready ? .isButton : [])
    }

    /// Press squish on the hover bubble; a click there starts dictation.
    private func pressGesture(_ state: FlowPillState) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard state == .ready, !pressed else { return }
                withAnimation(FlowPillMotion.pick(FlowPillMotion.pressDown, reduce: access.reduceMotion)) { pressed = true }
            }
            .onEnded { value in
                let wasPressed = pressed
                withAnimation(FlowPillMotion.pick(FlowPillMotion.pop, reduce: access.reduceMotion)) { pressed = false }
                // A press that became a drag moved the pill; it is not a click.
                guard !model.dragMoved else { return }
                let s = state.size
                let inside = abs(value.location.x - s.width / 2) <= s.width / 2 + 18
                    && value.location.y >= -18 && value.location.y <= s.height + 18
                guard wasPressed, inside else { return }
                NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
                model.pillClicked()
            }
    }

    @ViewBuilder
    private func content(_ kind: FlowPillContent, state: FlowPillState, shown: Bool) -> some View {
        switch kind {
        case .beads:
            beads(shown ? state : lastBeadState, paused: !shown)
        case .handsFree:
            HStack(spacing: 0) {
                FlowPillBubbleButton(kind: .cancel, access: access) { model.onCancel() }
                Spacer(minLength: 0)
                beads(.handsFree, paused: !shown)
                Spacer(minLength: 0)
                FlowPillBubbleButton(kind: .stop, access: access) { model.onStop() }
            }
            .padding(.horizontal, FlowPillGeometry.buttonInset)
        case .warmingUp:
            FlowPillFillingSlot(since: model.loadingSince, fixedElapsed: model.fixedTime, paused: !shown)
        case .unavailable:
            Capsule(style: .continuous)
                .strokeBorder(FlowPillPalette.quietInk, style: StrokeStyle(lineWidth: 1.25, lineCap: .round, dash: [2.5, 2.5]))
                .frame(width: 20, height: 5)
        case .success:
            FlowPillCheck(animated: model.fixedTime == nil && !access.reduceMotion, shown: shown)
        case .error:
            Image(systemName: "exclamationmark")
                .font(.system(size: 12, weight: .heavy, design: .rounded))
                .foregroundStyle(FlowPillPalette.ink)
        }
    }

    private func beads(_ state: FlowPillState, paused: Bool) -> some View {
        let mode: FlowPillBeads.Mode
        switch state {
        case .initializing: mode = .warming
        case .processing: mode = .sweep
        default: mode = .live(model.level)
        }
        return FlowPillBeads(mode: mode, fixedTime: model.fixedTime, reduceMotion: access.reduceMotion, paused: paused)
    }

    private func accessibilityLabel(_ s: FlowPillState) -> String {
        switch s {
        case .hidden, .resting: return "Jott"
        case .ready: return "Jott, click to dictate"
        case .initializing: return "Jott, starting the microphone"
        case .listening, .handsFree: return "Jott, listening"
        case .processing: return "Jott, transcribing"
        case .success: return "Jott, text inserted"
        case .warmingUp: return "Jott, getting ready"
        case .unavailable: return "Jott, dictation unavailable"
        case .error: return "Jott, something went wrong"
        }
    }
}

/// Accent light under the glass. The glass samples it, so the capsule picks up
/// a frosted accent core; while listening it brightens with the voice.
private struct FlowPillGlow: View {
    let state: FlowPillState
    let level: Double
    let size: CGSize
    let hidden: Bool

    var body: some View {
        Capsule()
            .fill(FlowPillPalette.glow)
            .frame(width: size.width * 0.72, height: max(6, size.height * 0.55))
            .blur(radius: state == .resting ? 5 : 7)
            .offset(y: state == .resting ? 2 : 3)
            .opacity(hidden ? 0 : opacity)
            .allowsHitTesting(false)
    }

    private var opacity: Double {
        switch state {
        case .hidden, .unavailable, .resting: return 0
        case .warmingUp: return 0.12
        case .ready: return 0.45
        case .initializing: return 0.2
        case .listening, .handsFree: return 0.25 + 0.4 * min(1, level)
        case .processing: return 0.35
        case .success: return 0.6
        case .error: return 0
        }
    }
}

/// "Getting ready": an empty slot that fills with the accent like a slow tide.
struct FlowPillFillingSlot: View {
    let since: Date
    /// Seconds since loading began, for deterministic renders.
    let fixedElapsed: Double?
    /// Hidden: the clock stops.
    var paused = false

    var body: some View {
        if let fixedElapsed {
            slot(FlowPillWarmUpMath.fill(elapsed: fixedElapsed))
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 20, paused: paused)) { context in
                slot(FlowPillWarmUpMath.fill(elapsed: context.date.timeIntervalSince(since)))
            }
        }
    }

    private func slot(_ fill: Double) -> some View {
        let w: CGFloat = 20, h: CGFloat = 4
        return ZStack(alignment: .leading) {
            Capsule(style: .continuous).fill(FlowPillPalette.quietFillHover)
            Capsule(style: .continuous)
                .fill(LinearGradient(colors: [FlowPillPalette.accentLit, FlowPillPalette.accentDeep],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: max(h, w * fill))
        }
        .frame(width: w, height: h)
    }
}

/// Nine accent jelly beads.
struct FlowPillBeads: View {
    enum Mode: Equatable { case warming, live(Double), sweep }

    var mode: Mode
    var fixedTime: Double?
    var reduceMotion: Bool
    /// Hidden: the clock stops.
    var paused = false

    var body: some View {
        if let fixedTime {
            row(time: fixedTime)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: paused)) { context in
                row(time: context.date.timeIntervalSinceReferenceDate)
            }
        }
    }

    private func row(time t: Double) -> some View {
        HStack(alignment: .center, spacing: FlowPillBeadMath.gap) {
            ForEach(0..<FlowPillBeadMath.count, id: \.self) { i in
                bead(height: height(i, t), opacity: opacity(i, t))
            }
        }
        .frame(height: FlowPillBeadMath.containerHeight)
    }

    private func bead(height h: Double, opacity o: Double) -> some View {
        Capsule(style: .continuous)
            .fill(LinearGradient(colors: [FlowPillPalette.accentLit, FlowPillPalette.accentDeep],
                                 startPoint: .top, endPoint: .bottom))
            .overlay(Capsule(style: .continuous).strokeBorder(FlowPillPalette.accentRim, lineWidth: 0.5))
            .frame(width: FlowPillBeadMath.width, height: h)
            .opacity(o)
    }

    private func height(_ i: Int, _ t: Double) -> Double {
        switch mode {
        case .warming:
            return FlowPillBeadMath.height(index: i, level: 0, time: reduceMotion ? nil : t)
        case .live(let level):
            return FlowPillBeadMath.height(index: i, level: level, time: reduceMotion ? nil : t)
        case .sweep:
            return reduceMotion ? FlowPillBeadMath.minHeight : FlowPillSweepMath.height(index: i, time: t)
        }
    }

    private func opacity(_ i: Int, _ t: Double) -> Double {
        switch mode {
        case .warming:
            // Fade in from the centre outward over the first moments.
            return 0.3
        case .live(let level):
            return FlowPillBeadMath.opacity(level: level)
        case .sweep:
            // Reduce Motion: the whole row breathes in opacity instead of a travelling band.
            return reduceMotion ? 0.55 + 0.3 * sin(2 * .pi * t / 1.6) : FlowPillSweepMath.opacity(index: i, time: t)
        }
    }
}

/// The "inserted" check: an accent stroke that draws itself in each time it
/// is shown.
struct FlowPillCheck: View {
    let animated: Bool
    var shown = true
    @State private var drawn: CGFloat

    init(animated: Bool, shown: Bool = true) {
        self.animated = animated
        self.shown = shown
        _drawn = State(initialValue: animated ? 0 : 1)
    }

    var body: some View {
        FlowPillCheckShape()
            .trim(from: 0, to: drawn)
            .stroke(LinearGradient(colors: [FlowPillPalette.accentLit, FlowPillPalette.accentDeep],
                                   startPoint: .top, endPoint: .bottom),
                    style: StrokeStyle(lineWidth: 2.75, lineCap: .round, lineJoin: .round))
            .frame(width: 13, height: 10)
            .onAppear { if shown { draw() } }
            .onChange(of: shown) { _, now in if now { draw() } }
    }

    private func draw() {
        guard animated else { return }
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) { drawn = 0 }
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.32).delay(0.1)) { drawn = 1 }
        }
    }
}

private struct FlowPillCheckShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.55))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.36, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        return p
    }
}

/// Error head shake (a GeometryEffect so it animates on the render server).
private struct FlowPillShake: GeometryEffect {
    var progress: Double
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: FlowPillShakeMath.offset(progress), y: 0))
    }
}

/// The round buttons of the hands-free pill: a quiet cancel bubble and the
/// one filled accent stop bubble. Their tooltips come from the controller's
/// pointer poll (`FlowPillModel.setHoveredButton`): SwiftUI hover events never
/// reach this non-activating panel, so the buttons have no hover state.
struct FlowPillBubbleButton: View {
    let kind: FlowPillButton
    fileprivate let access: FlowPillAccessibility
    let action: () -> Void

    fileprivate init(kind: FlowPillButton, access: FlowPillAccessibility, action: @escaping () -> Void) {
        self.kind = kind
        self.access = access
        self.action = action
    }

    var body: some View {
        Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            action()
        } label: {
            face
        }
        .buttonStyle(FlowPillBubbleStyle(reduceMotion: access.reduceMotion))
        .accessibilityLabel(kind.tooltip)
    }

    private var face: some View {
        ZStack {
            switch kind {
            case .cancel:
                Circle().fill(FlowPillPalette.quietFill)
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold, design: .rounded))
                    .foregroundStyle(FlowPillPalette.quietInk)
            case .stop:
                Circle()
                    .fill(LinearGradient(colors: [FlowPillPalette.accentLit, FlowPillPalette.accentDeep],
                                         startPoint: .top, endPoint: .bottom))
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 7, height: 7)
            }
        }
        .frame(width: FlowPillGeometry.buttonDiameter, height: FlowPillGeometry.buttonDiameter)
        // The target reaches a little past the drawn circle.
        .contentShape(Circle().inset(by: -FlowPillGeometry.buttonHitReach))
    }
}

/// Squeeze on press.
private struct FlowPillBubbleStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1)
            .animation(FlowPillMotion.pick(configuration.isPressed ? FlowPillMotion.pressDown : FlowPillMotion.pop,
                                           reduce: reduceMotion),
                       value: configuration.isPressed)
    }
}

// MARK: - Tooltip and key chip

/// Glass capsule with rounded 13 pt text; `{key}` becomes a keycap.
struct FlowPillTooltipView: View {
    let tooltip: FlowPillTooltip
    fileprivate let access: FlowPillAccessibility

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                if seg == "{key}", let key = tooltip.keyLabel {
                    FlowPillKeyChip(label: key)
                } else {
                    Text(seg)
                }
            }
        }
        .font(FlowPillFonts.body(13, weight: .medium))
        .foregroundStyle(FlowPillPalette.ink)
        .padding(.vertical, 8)
        .padding(.horizontal, 14)
        .modifier(FlowPillGlass(shape: Capsule(style: .continuous), reduceTransparency: access.reduceTransparency))
        .fixedSize()
    }

    private var segments: [String] {
        var out: [String] = []
        var rest = Substring(tooltip.text)
        while let r = rest.range(of: "{key}") {
            let before = rest[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
            if !before.isEmpty { out.append(before) }
            out.append("{key}")
            rest = rest[r.upperBound...]
        }
        let tail = rest.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { out.append(tail) }
        return out
    }
}

/// A small keycap: warm ceramic face standing on a accent-tinted skirt.
struct FlowPillKeyChip: View {
    let label: String

    var body: some View {
        Text(label)
            .font(FlowPillFonts.body(11.5, weight: .semibold))
            .foregroundStyle(FlowPillPalette.keyInk)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .frame(height: 18)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(FlowPillPalette.keyFace))
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(FlowPillPalette.keySkirt).offset(y: 2))
            .padding(.bottom, 2)
    }
}

// MARK: - Notice card

/// A glass card that grows out of the pill: status bubble, title, optional
/// accent action, close.
struct FlowPillNoticeCard: View {
    @ObservedObject var model: FlowPillModel
    let notice: FlowPillNotice
    fileprivate let access: FlowPillAccessibility

    /// The card is at most 440 pt wide; longer titles wrap instead of truncating.
    static let maxCardWidth: CGFloat = 440

    var body: some View {
        HStack(spacing: 10) {
            status
            FlowPillCappedWidth(maxWidth: maxTitleWidth) {
                Text(notice.title)
                    .font(FlowPillFonts.body(14, weight: .semibold))
                    .foregroundStyle(FlowPillPalette.ink)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let action = notice.action {
                FlowPillActionButton(title: action.title, access: access,
                                     hovered: model.hoveredNoticePart == .action) { action.handler() }
            }
            FlowPillCloseButton(access: access, hovered: model.hoveredNoticePart == .close) { model.closeNotice() }
        }
        .padding(.vertical, 10)
        .padding(.leading, notice.status == .info ? 18 : 12)
        .padding(.trailing, 10)
        .modifier(FlowPillGlass(shape: RoundedRectangle(cornerRadius: 22, style: .continuous),
                                reduceTransparency: access.reduceTransparency))
        .fixedSize()
        .flowPillNoticePartFrame(.card)

        .accessibilityElement(children: .contain)
        .accessibilityLabel(notice.title)
    }

    @ViewBuilder private var status: some View {
        switch notice.status {
        case .error:
            ZStack {
                Circle().fill(FlowPillPalette.quietFill)
                Image(systemName: "exclamationmark")
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .foregroundStyle(FlowPillPalette.ink)
            }
            .frame(width: 26, height: 26)
        case .info:
            // No bubble: the action button is the card's one accent.
            EmptyView()
        }
    }

    /// Longest single title line before it wraps, keeping the card within 440 pt.
    private var maxTitleWidth: CGFloat {
        Self.maxCardWidth - (22 + 26 + 26 + 20 + (notice.action == nil ? 0 : 96))
    }
}

/// Where the card and its buttons are, for the controller's pointer poll.
private struct FlowPillNoticePartsKey: PreferenceKey {
    static let defaultValue: [FlowPillNoticePart: CGRect] = [:]
    static func reduce(value: inout [FlowPillNoticePart: CGRect], nextValue: () -> [FlowPillNoticePart: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private extension View {
    /// Reports this view's frame as one part of the notice card.
    func flowPillNoticePartFrame(_ button: FlowPillNoticePart) -> some View {
        background(GeometryReader { proxy in
            Color.clear.preference(key: FlowPillNoticePartsKey.self,
                                   value: [button: proxy.frame(in: .named(FlowPillRootView.coordinateSpace))])
        })
    }
}

/// Lays its child out at its natural single-line width, or wraps it at
/// `maxWidth` when that is wider, so the card hugs short titles.
struct FlowPillCappedWidth: Layout {
    var maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let ideal = child.sizeThatFits(.unspecified)
        if ideal.width <= maxWidth { return ideal }
        return child.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// Accent capsule button with press squish. A real `Button`, like the
/// hands-free buttons: a press and release are one click however fast they
/// come. Hover comes from the controller's pointer poll
/// (`FlowPillModel.hoveredNoticePart`): SwiftUI hover never reaches this
/// non-activating panel.
struct FlowPillActionButton: View {
    let title: String
    fileprivate let access: FlowPillAccessibility
    var hovered = false
    let perform: () -> Void

    var body: some View {
        Button(action: perform) {
            Text(title)
                .font(FlowPillFonts.body(13.5, weight: .semibold))
                .foregroundStyle(Color.white)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background(Capsule(style: .continuous)
                    .fill(LinearGradient(colors: [FlowPillPalette.actionTop, FlowPillPalette.actionBottom],
                                         startPoint: .top, endPoint: .bottom))
                    .brightness(hovered ? 0.05 : 0))
                .contentShape(Capsule())
        }
        .buttonStyle(FlowPillCardButtonStyle(pressedScale: 0.92, hoveredScale: 1.03, hovered: hovered,
                                             reduceMotion: access.reduceMotion))
        .flowPillNoticePartFrame(.action)
        .accessibilityLabel(title)
    }
}

private struct FlowPillCloseButton: View {
    fileprivate let access: FlowPillAccessibility
    var hovered = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(hovered ? FlowPillPalette.ink : FlowPillPalette.quietInk)
                .frame(width: 26, height: 26)
                .background(Circle().fill(hovered ? FlowPillPalette.quietFillHover : FlowPillPalette.quietFill.opacity(0)))
                .contentShape(Circle())
        }
        .buttonStyle(FlowPillCardButtonStyle(pressedScale: 0.86, hoveredScale: 1, hovered: hovered,
                                             reduceMotion: access.reduceMotion))
        .flowPillNoticePartFrame(.close)
        .accessibilityLabel("Close")
    }
}

/// The card buttons' squeeze on press and lift on hover (same springs as before).
private struct FlowPillCardButtonStyle: ButtonStyle {
    let pressedScale: CGFloat
    let hoveredScale: CGFloat
    let hovered: Bool
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : (hovered ? hoveredScale : 1))
            .animation(FlowPillMotion.pick(configuration.isPressed ? FlowPillMotion.pressDown : FlowPillMotion.pop,
                                           reduce: reduceMotion),
                       value: configuration.isPressed)
            .animation(FlowPillMotion.pick(FlowPillMotion.hover, reduce: reduceMotion), value: hovered)
    }
}
