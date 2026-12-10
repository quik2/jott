import AppKit
import SwiftUI

/// Settings > Look: a small screen that shows the choices at once (a
/// miniature Jott window in the accent and appearance, and the pill where it
/// sits; click a spot to move it), then the accent and the appearance.
struct JotSettingsLook: View {
    @Environment(JotServices.self) private var services

    var body: some View {
        let settings = services.settings
        JotSettingsPage(section: .look) {
            JotSettingsGroup(footer: "Click a spot on the screen to move the pill, or drag the pill itself.") {
                JotLookPreview(position: settings.binding(\.pillPosition))
                    .padding(.horizontal, JotMetric.cardPaddingH)
                    .padding(.top, 6)
                    .padding(.bottom, 10)
                JotSettingsDivider()
                JotSettingsRow("Accent colour") {
                    JotAccentSwatches(selection: settings.binding(\.accentColor))
                }
                JotSettingsDivider()
                JotSettingsRow("Appearance") {
                    Picker("", selection: settings.binding(\.windowAppearance)) {
                        ForEach(JotWindowAppearance.menuOrder) { Text($0.title).tag($0) }
                    }
                    .jotSegmentedPicker("Appearance")
                }
            }
        }
    }
}

// MARK: - Preview screen

/// A miniature Mac screen: a menu bar, a small Jott window drawn with the
/// accent's roles, and the six spots the pill can sit in. The chosen spot
/// holds the pill (dark glass, accent bars, as it looks while listening);
/// the others are quiet outlines that can be clicked.
struct JotLookPreview: View {
    @Binding var position: JotPillPosition

    @Namespace private var ns
    @Environment(\.jotReduceMotion) private var reduceMotion

    private static let size = CGSize(width: 352, height: 220)
    private static let menuBar: CGFloat = 11
    private static let radius: CGFloat = 14

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        ZStack {
            // The desktop: a quiet neutral with a little light from the top.
            shape.fill(JotColor.capsule)
            LinearGradient(colors: [JotColor.hover, .clear], startPoint: .top, endPoint: .bottom)
            VStack(spacing: 0) {
                menuBar
                Spacer(minLength: 0)
            }
            JotMiniWindow()
                .frame(width: 176, height: 118)
                .offset(x: -36, y: 2)
            spots
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(JotColor.hairline, lineWidth: 1))
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pill position")
    }

    private var menuBar: some View {
        HStack(spacing: 5) {
            Capsule().fill(JotColor.quiet.opacity(0.5)).frame(width: 14, height: 3)
            Capsule().fill(JotColor.quiet.opacity(0.35)).frame(width: 22, height: 3)
            Spacer(minLength: 0)
            Capsule().fill(JotColor.quiet.opacity(0.35)).frame(width: 18, height: 3)
            Capsule().fill(JotColor.quiet.opacity(0.5)).frame(width: 10, height: 3)
        }
        .padding(.horizontal, 10)
        .frame(height: Self.menuBar)
        .background(JotColor.hover)
    }

    private var spots: some View {
        VStack(spacing: 0) {
            row([.topLeft, .topCenter, .topRight])
            Spacer(minLength: 0)
            row([.bottomLeft, .bottomCenter, .bottomRight])
        }
        .padding(.top, Self.menuBar + 4)
        .padding(.bottom, 6)
        .padding(.horizontal, 8)
        .animation(JotMotion.pick(JotMotion.snappy, reduceMotion: reduceMotion), value: position)
    }

    private func row(_ positions: [JotPillPosition]) -> some View {
        HStack(spacing: 0) {
            ForEach(positions) { spot($0) }
        }
    }

    private func spot(_ spot: JotPillPosition) -> some View {
        JotPillSpot(isSelected: spot == position, ns: ns) {
            guard spot != position else { return }
            position = spot
            JotHaptics.tap()
        }
        .frame(maxWidth: .infinity, alignment: alignment(spot))
        .help(spot.title)
        .accessibilityLabel(spot.title)
        .accessibilityAddTraits(spot == position ? [.isSelected] : [])
    }

    private func alignment(_ spot: JotPillPosition) -> Alignment {
        switch spot {
        case .topLeft, .bottomLeft: return .leading
        case .topRight, .bottomRight: return .trailing
        default: return .center
        }
    }
}

/// One spot on the preview screen: the pill itself, or an outline to click.
private struct JotPillSpot: View {
    let isSelected: Bool
    let ns: Namespace.ID
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            ZStack {
                if isSelected {
                    JotLookPill().matchedGeometryEffect(id: "pill", in: ns)
                } else {
                    Capsule(style: .continuous)
                        .strokeBorder(hovered ? JotColor.secondary.opacity(0.6) : JotColor.quiet.opacity(0.55),
                                      style: StrokeStyle(lineWidth: 1, dash: [2.5, 2]))
                        .background(Capsule(style: .continuous).fill(hovered ? JotColor.hover : .clear))
                        .frame(width: 30, height: 11)
                }
            }
            .frame(width: 44, height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(JotBubblePress(scale: 0.9))
        .onHover { hovered = $0 }
        .animation(JotMotion.hover, value: hovered)
    }
}

/// The pill as it looks while listening, small: dark glass, accent bars.
private struct JotLookPill: View {
    private static let heights: [CGFloat] = [0.4, 0.7, 0.55, 1, 0.75, 0.9, 0.5, 0.65]

    var body: some View {
        HStack(spacing: 1.5) {
            ForEach(Array(Self.heights.enumerated()), id: \.offset) { _, h in
                Capsule().fill(JotColor.vivid).frame(width: 1.5, height: 2 + 5 * h)
            }
        }
        .frame(width: 34, height: 13)
        .background(Capsule(style: .continuous).fill(JotColor.pillFace))
        .overlay(Capsule(style: .continuous).strokeBorder(JotColor.pillBorder, lineWidth: 0.5))
        .shadow(color: JotColor.cardShadow, radius: 2, y: 1)
        .accessibilityHidden(true)
    }
}

/// A small Jott window drawn with the accent's roles: the sidebar's selected
/// row (selection wash, ink), text, and a primary button (fill).
private struct JotMiniWindow: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        HStack(spacing: 0) {
            // Sidebar
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 3) {
                    ForEach(0..<3, id: \.self) { _ in Circle().fill(JotColor.quiet.opacity(0.45)).frame(width: 5, height: 5) }
                }
                .padding(.bottom, 6)
                HStack(spacing: 4) {
                    Circle().fill(JotColor.ink).frame(width: 5, height: 5)
                    Capsule().fill(JotColor.ink.opacity(0.7)).frame(width: 22, height: 3)
                }
                .padding(.horizontal, 5)
                .frame(maxWidth: .infinity, minHeight: 12, alignment: .leading)
                .background(Capsule().fill(JotColor.tintSelection))
                ForEach(0..<2, id: \.self) { i in
                    HStack(spacing: 4) {
                        Circle().fill(JotColor.quiet.opacity(0.5)).frame(width: 5, height: 5)
                        Capsule().fill(JotColor.quiet.opacity(0.4)).frame(width: i == 0 ? 26 : 18, height: 3)
                    }
                    .padding(.horizontal, 5)
                    .frame(height: 12)
                }
                Spacer(minLength: 0)
            }
            .padding(7)
            .frame(width: 58)
            .frame(maxHeight: .infinity)
            .background(JotColor.hover)
            // Page
            VStack(alignment: .leading, spacing: 6) {
                Capsule().fill(JotColor.primary.opacity(0.75)).frame(width: 52, height: 5)
                    .padding(.bottom, 2)
                ForEach([78, 64, 72], id: \.self) { w in
                    Capsule().fill(JotColor.quiet.opacity(0.35)).frame(width: CGFloat(w), height: 3)
                }
                Spacer(minLength: 0)
                Capsule().fill(JotColor.fill).frame(width: 34, height: 11)
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(shape.fill(JotColor.card))
        .clipShape(shape)
        .overlay(shape.strokeBorder(JotColor.hairline, lineWidth: 0.5))
        .shadow(color: JotColor.cardShadow, radius: 8, y: 3)
        .accessibilityHidden(true)
    }
}

// MARK: - Accent swatches

/// One round swatch per preset, then one that opens the system colour
/// picker. The chosen one wears a ring in the focus style.
struct JotAccentSwatches: View {
    @Binding var selection: JotAccentChoice

    @State private var picker = JotColorPanelBridge()
    @Environment(\.jotReduceMotion) private var reduceMotion

    private static let diameter: CGFloat = 20
    /// Each preset's fill, as it would look once chosen.
    private static let presetFills: [(JotAccentPreset, Color)] = JotAccentPreset.allCases.map { preset in
        let f = preset.palette.fill
        return (preset, JotColor.dynamic(f.light, f.dark, hcLight: f.hcLight, hcDark: f.hcDark))
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Self.presetFills, id: \.0) { preset, fill in
                swatch(choice: .preset(preset), label: preset.name) {
                    Circle().fill(fill)
                } action: {
                    choose(.preset(preset))
                }
            }
            swatch(choice: customChoice, label: "Custom colour") {
                if case .custom(let rgb) = selection {
                    let f = JotAccentPalette.derive(from: rgb).fill
                    Circle().fill(JotColor.dynamic(f.light, f.dark, hcLight: f.hcLight, hcDark: f.hcDark))
                } else {
                    Circle().fill(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red],
                                                  center: .center))
                }
            } action: {
                // Follows the drag in the panel: no haptic or animation per step.
                picker.open(current: selection.base) { rgb in selection = .custom(rgb) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Accent colour")
    }

    /// The custom swatch counts as selected while a custom colour is in use.
    private var customChoice: JotAccentChoice? {
        if case .custom = selection { return selection }
        return nil
    }

    private func swatch(choice: JotAccentChoice?, label: String, @ViewBuilder face: () -> some View,
                        action: @escaping () -> Void) -> some View {
        let selected = choice == selection
        return Button(action: action) {
            face()
                .frame(width: Self.diameter, height: Self.diameter)
                .padding(4)
                .overlay(Circle().strokeBorder(JotColor.tintFocus, lineWidth: 2).opacity(selected ? 1 : 0))
                .contentShape(Circle())
        }
        .buttonStyle(JotBubblePress(scale: 0.9))
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func choose(_ choice: JotAccentChoice) {
        guard choice != selection else { return }
        JotHaptics.snap()
        withAnimation(JotMotion.pick(JotMotion.snappy, reduceMotion: reduceMotion)) { selection = choice }
    }
}

/// Opens the shared system colour panel and reports each colour picked
/// (continuously, so the whole app follows the drag).
@MainActor
final class JotColorPanelBridge: NSObject {
    private var onPick: ((JotRGB) -> Void)?

    func open(current: JotRGB, onPick: @escaping (JotRGB) -> Void) {
        let panel = NSColorPanel.shared
        panel.setTarget(nil)
        panel.setAction(nil)
        panel.showsAlpha = false
        panel.isContinuous = true
        panel.color = NSColor(srgbRed: current.r, green: current.g, blue: current.b, alpha: 1)
        self.onPick = onPick
        panel.setTarget(self)
        panel.setAction(#selector(colorChanged(_:)))
        panel.orderFront(nil)
    }

    @objc private func colorChanged(_ sender: NSColorPanel) {
        guard let c = sender.color.usingColorSpace(.sRGB) else { return }
        onPick?(JotRGB(r: Double(c.redComponent), g: Double(c.greenComponent), b: Double(c.blueComponent)))
    }
}
