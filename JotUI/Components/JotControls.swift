import AppKit
import SwiftUI

// Reusable controls: glass capsules, bubbly sizes, presses that squish.

// MARK: - Text button

/// Plain text button (setup "Back").
struct JotTextButtonStyle: ButtonStyle {
    /// The hover plate's inset around the text.
    static let horizontalPadding: CGFloat = 16

    func makeBody(configuration: Configuration) -> some View {
        TextButtonBody(configuration: configuration)
    }

    private struct TextButtonBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovered = false

        var body: some View {
            configuration.label
                .font(JotFont.button)
                .foregroundStyle(hovered ? JotColor.primary : JotColor.secondary)
                .padding(.horizontal, JotTextButtonStyle.horizontalPadding)
                .frame(height: JotMetric.buttonHeight)
                .background(Capsule().fill(hovered ? JotColor.hover : .clear))
                .contentShape(Capsule())
                .scaleEffect(configuration.isPressed ? JotMotion.pressScale : 1)
                .animation(configuration.isPressed ? JotMotion.pressDown : JotMotion.pop, value: configuration.isPressed)
                .animation(JotMotion.hover, value: hovered)
                .onHover { hovered = $0 }
        }
    }
}

// MARK: - Bubble toggle

/// A switch that feels like a bubble: the knob squishes wide while you hold
/// it, slides with a soft spring, and turns to glass under your finger.
struct JotBubbleToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        BubbleToggle(configuration: configuration)
    }

    private struct BubbleToggle: View {
        let configuration: Configuration
        @State private var pressed = false
        @State private var hovered = false
        @Environment(\.jotReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var isEnabled

        private let width: CGFloat = 58, height: CGFloat = 34, knob: CGFloat = 28

        var body: some View {
            let on = configuration.isOn
            HStack(spacing: 12) {
                configuration.label
                    .frame(maxWidth: .infinity, alignment: .leading)
                ZStack(alignment: .leading) {
                    Capsule().fill(JotColor.capsule.opacity(2.4))
                        .overlay(Capsule().strokeBorder(JotColor.hairline, lineWidth: 0.5))
                    // The accent "liquid": fills behind the knob and sloshes
                    // past it a little before settling (pop spring).
                    JotAccentFill(shape: Capsule())
                        .frame(width: on || !JotPlayful.enabled ? width : knob + 6)
                        .opacity(on ? 1 : 0)
                    Capsule()
                        .fill(JotColor.knob)
                        .frame(width: pressed && JotPlayful.enabled && !reduceMotion ? knob + 9 : knob, height: knob)
                        .shadow(color: JotColor.knobShadow, radius: 3, y: 1.5)
                        .overlay(Capsule().strokeBorder(JotColor.hairline, lineWidth: 0.5))
                        .scaleEffect(pressed && !reduceMotion ? 0.94 : 1)
                        .padding(3)
                        .frame(maxWidth: .infinity, alignment: on ? .trailing : .leading)
                }
                .frame(width: width, height: height)
                .jotHitSlop(8)
                .onHover { hovered = $0 }
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { _ in if !pressed { withAnimation(JotMotion.pressDown) { pressed = true } } }
                    .onEnded { _ in
                        withAnimation(reduceMotion ? JotMotion.reduced : (JotPlayful.enabled ? JotMotion.pop : JotMotion.snappy)) {
                            pressed = false
                            configuration.isOn.toggle()
                        }
                        JotHaptics.tap()
                    })
                .animation(JotMotion.hover, value: hovered)
            }
            .opacity(isEnabled ? 1 : 0.45)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isToggle)
            .accessibilityValue(on ? "On" : "Off")
            .accessibilityAction { configuration.isOn.toggle() }
        }
    }
}

// MARK: - Level meter

/// A row of rounded bars that light up with the input level: lit ones full
/// height in the accent fill, the rest at 70% in the quiet capsule colour.
///
/// Core Animation draws it, outside SwiftUI. The level changes dozens of
/// times a second; drawn by SwiftUI, every change and every frame of its
/// easing re-rendered the whole window (about a third of a core with Settings
/// open). Here the bars watch `source` themselves, and each change is a few
/// layer properties that the render server animates.
struct JotLevelMeter: NSViewRepresentable {
    let source: any InputLevelProviding
    var bars: Int = 20
    var height: CGFloat = 16
    var barWidth: CGFloat = 4
    /// Read here, in SwiftUI, so an accent or appearance change reaches the bars.
    var on: Color = JotColor.fill
    var off: Color = JotColor.capsule.opacity(1.6)

    func makeNSView(context: Context) -> JotLevelBarsView {
        JotLevelBarsView(source: source, bars: bars, height: height, barWidth: barWidth)
    }

    func updateNSView(_ view: JotLevelBarsView, context: Context) {
        view.setColors(on: on.resolve(in: context.environment).cgColor,
                       off: off.resolve(in: context.environment).cgColor)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: JotLevelBarsView, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }
}

final class JotLevelBarsView: NSView {
    private let source: any InputLevelProviding
    private let bars: Int
    private let height: CGFloat
    private let barWidth: CGFloat
    private var barLayers: [CALayer] = []
    private var lit = -1
    private var on: CGColor = .black
    private var off: CGColor = .clear

    init(source: any InputLevelProviding, bars: Int, height: CGFloat, barWidth: CGFloat) {
        self.source = source
        self.bars = bars
        self.height = height
        self.barWidth = barWidth
        super.init(frame: .zero)
        wantsLayer = true
        for _ in 0..<bars {
            let bar = CALayer()
            bar.cornerRadius = barWidth / 2
            layer?.addSublayer(bar)
            barLayers.append(bar)
        }
        track()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: CGFloat(bars) * barWidth + CGFloat(bars - 1) * barWidth * 0.8, height: height)
    }

    override func layout() {
        super.layout()
        apply(animated: false)
    }

    func setColors(on: CGColor, off: CGColor) {
        guard on != self.on || off != self.off else { return }
        self.on = on
        self.off = off
        apply(animated: false)
    }

    /// Follows `source.level` without SwiftUI; re-arms itself after each change.
    private func track() {
        let level = withObservationTracking { source.level } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.track() } }
        }
        let next = Int((level.clamped(to: 0...1) * Double(bars)).rounded())
        guard next != lit else { return }
        lit = next
        apply(animated: true)
    }

    private func apply(animated: Bool) {
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(0.08)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }
        let spacing = barWidth * 0.8
        for (i, bar) in barLayers.enumerated() {
            let isLit = i < lit
            let h = isLit ? height : height * 0.7
            bar.frame = CGRect(x: CGFloat(i) * (barWidth + spacing), y: (bounds.height - h) / 2, width: barWidth, height: h)
            bar.backgroundColor = isLit ? on : off
        }
        CATransaction.commit()
    }

    // VoiceOver: one level indicator.
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .levelIndicator }
    override func accessibilityLabel() -> String? { "Input level" }
    override func accessibilityValue() -> Any? { "\(Int(source.level.clamped(to: 0...1) * 100)) percent" }
}

/// Large voice-reactive bars for setup step 2: centre bars react most.
struct JotVoiceBars: View {
    var level: Double
    var count: Int = 15
    var maxHeight: CGFloat = 64

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 6) {
                ForEach(0..<count, id: \.self) { i in
                    let center = Double(count - 1) / 2
                    let falloff = 1 - abs(Double(i) - center) / (center + 1)
                    let wobble = 0.75 + 0.25 * sin(t * 9 + Double(i) * 0.9)
                    let h = 8 + (maxHeight - 8) * level.clamped(to: 0...1) * falloff * wobble
                    Capsule()
                        .fill(JotColor.fill)
                        .opacity(0.45 + 0.55 * falloff)
                        .frame(width: 8, height: h)
                }
            }
            .frame(height: maxHeight)
        }
        .accessibilityElement()
        .accessibilityLabel("Microphone level")
        .accessibilityValue(level > 0.15 ? "Hearing you" : "Quiet")
    }
}

// MARK: - Flow layout

/// Wraps children onto new lines, left-aligned (dictionary chips).
struct JotFlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, maxX: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0; y += lineHeight + lineSpacing; lineHeight = 0
            }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: proposal.width ?? maxX, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineHeight: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX; y += lineHeight + lineSpacing; lineHeight = 0
            }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

// MARK: - Toast

struct JotToast: Identifiable, Equatable {
    let id = UUID()
    let message: String
    var symbol: String = "checkmark"
    var actionTitle: String?

    static func == (a: JotToast, b: JotToast) -> Bool { a.id == b.id }
}

/// A glass capsule that rises from the bottom edge.
struct JotToastView: View {
    let toast: JotToast
    var onAction: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(JotAccentFill(shape: Circle()))
                .symbolEffect(.bounce, value: JotPlayful.enabled ? toast.id : nil)
            Text(toast.message)
                .font(JotFont.rowEmphasis)
                .foregroundStyle(JotColor.primary)
            if let title = toast.actionTitle {
                Button(title, action: onAction)
                    .buttonStyle(JotBubblePress())
                    .font(JotFont.make(.body, .bold))
                    .foregroundStyle(JotColor.ink)
                    .padding(.leading, 4)
                    .keyboardShortcut("z", modifiers: .command)
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 20)
        .frame(height: 46)
        .jotGlassCapsule(lifted: true)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - App icon

/// An app's icon by bundle id, falling back to a neutral symbol.
struct JotAppIcon: View {
    let bundleID: String?
    var size: CGFloat = 16

    var body: some View {
        if let image = Self.icon(for: bundleID) {
            Image(nsImage: image).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            Image(systemName: "app")
                .font(.system(size: size * 0.8))
                .foregroundStyle(JotColor.tertiary)
                .frame(width: size, height: size)
        }
    }

    @MainActor private static var cache: [String: NSImage] = [:]

    @MainActor static func icon(for bundleID: String?) -> NSImage? {
        guard let bundleID else { return nil }
        if let hit = cache[bundleID] { return hit }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        cache[bundleID] = image
        return image
    }
}

/// The app's own icon (the running app's icon, which is Jott's once integrated).
struct JotAppIconImage: View {
    var size: CGFloat

    var body: some View {
        Image(nsImage: NSApp.applicationIconImage ?? NSImage())
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

// MARK: - Art

/// Generated hero art shipped in Resources/JotArt (see JotUI/Art).
enum JotArt: String {
    case welcome, microphone, accessibility, tryit, done, emptyhome, emptydictionary

    @MainActor static var cache: [String: NSImage] = [:]

    @MainActor var image: NSImage? {
        if let hit = Self.cache[rawValue] { return hit }
        let url = Bundle.main.url(forResource: rawValue, withExtension: "png", subdirectory: "JotArt")
            ?? Bundle.main.url(forResource: rawValue, withExtension: "png")
        let img = url.flatMap(NSImage.init(contentsOf:))
        Self.cache[rawValue] = img
        return img
    }
}

/// Floating hero art: scales in with a soft pop and drifts a few points
/// toward the pointer (parallax). Static under Reduce Motion.
struct JotHeroArt: View {
    let art: JotArt
    var height: CGFloat = 170
    var fallbackSymbol = "waveform"

    @State private var appeared = false
    @State private var tilt: CGSize = .zero
    @Environment(\.jotReduceMotion) private var reduceMotion
    @Environment(\.jotPointer) private var pointer

    var body: some View {
        Group {
            if let img = art.image {
                Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .modifier(JotAccentArt())
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: 56, weight: .light))
                    .foregroundStyle(JotColor.ink)
            }
        }
        .frame(height: height)
        .jotArtGround(width: height * 0.9, height: height * 0.16)
        .offset(x: tilt.width, y: tilt.height)
        .scaleEffect(appeared || reduceMotion ? 1 : 0.86)
        .opacity(appeared ? 1 : 0)
        .onAppear {
            withAnimation(reduceMotion ? JotMotion.reduced : JotMotion.pop.delay(0.08)) { appeared = true }
        }
        .onChange(of: pointer) { _, p in
            guard JotPlayful.enabled, !reduceMotion else { return }
            let target = p.map { CGSize(width: ($0.x - 0.5) * 12, height: ($0.y - 0.5) * 9) } ?? .zero
            withAnimation(.spring(response: 0.9, dampingFraction: 0.92)) { tilt = target }
        }
        .accessibilityHidden(true)
    }
}

/// The hero illustrations are bitmaps drawn in Lagoon. For any other accent
/// their hue is turned to the accent's (and their saturation scaled, so
/// Graphite gives grey art); Lagoon draws them untouched.
struct JotAccentArt: ViewModifier {
    func body(content: Content) -> some View {
        let palette = JotAccentStore.shared.palette
        if palette.changesArt {
            content
                .hueRotation(.degrees(palette.artHueRotation))
                .saturation(palette.artSaturation)
        } else {
            content
        }
    }
}

// MARK: - Helpers

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}

extension View {
    /// The standard glass panel used by tiles, groups and cards.
    func jotSurface(radius: CGFloat = JotMetric.cardRadius) -> some View {
        jotGlass(radius: radius)
    }

    /// The soft accent light pooled on the "ground" under every setup
    /// illustration (artwork, so it uses the bright `vivid` accent).
    func jotArtGround(width: CGFloat, height: CGFloat) -> some View {
        background(alignment: .bottom) {
            Ellipse()
                .fill(JotColor.vivid.opacity(0.28))
                .frame(width: width, height: height)
                .blur(radius: 18)
                .offset(y: 10)
        }
    }
}

extension EnvironmentValues {
    /// Pointer position in the window, 0...1 on both axes (nil when outside).
    /// Drives the hero art's parallax.
    @Entry var jotPointer: UnitPoint? = nil
}

/// Tracks the pointer over a container and publishes it as `jotPointer`.
struct JotPointerTracking: ViewModifier {
    @State private var pointer: UnitPoint?

    func body(content: Content) -> some View {
        GeometryReader { proxy in
            content
                .environment(\.jotPointer, pointer)
                .onContinuousHover(coordinateSpace: .local) { phase in
                    switch phase {
                    case .active(let p):
                        pointer = UnitPoint(x: p.x / max(proxy.size.width, 1), y: p.y / max(proxy.size.height, 1))
                    case .ended:
                        pointer = nil
                    }
                }
        }
    }
}

/// The small round × in the top corner of a floating panel (the Full Disk
/// Access helper, the Settings modal).
struct JotCloseButton: View {
    var help = "Close"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(JotFont.make(.label, .bold))
                .foregroundStyle(JotColor.secondary)
                .frame(width: JotMetric.smallIconButton, height: JotMetric.smallIconButton)
                .jotGlassCircle()
                .jotHitSlop()
        }
        .buttonStyle(JotBubblePress(scale: 0.9))
        .help(help)
        .accessibilityLabel(help)
    }
}
