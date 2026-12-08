import SwiftUI

/// A physical-looking keycap that visibly travels down when pressed.
/// Used in Settings (Shortcut), the Home empty state and setup's "Try it".
struct JotKeycap: View {
    enum Size {
        case small, medium, large

        var height: CGFloat {
            switch self { case .small: 30; case .medium: 48; case .large: 100 }
        }
        var minWidth: CGFloat {
            switch self { case .small: 34; case .medium: 54; case .large: 112 }
        }
        var radius: CGFloat {
            switch self { case .small: 9; case .medium: 13; case .large: 24 }
        }
        /// How far the cap sits above its skirt; the press travels this distance.
        var travel: CGFloat {
            switch self { case .small: 3; case .medium: 4; case .large: 7 }
        }
        var font: Font {
            switch self {
            case .small: return JotFont.make(.secondary, .semibold)
            case .medium: return JotFont.make(.large, .semibold)
            case .large: return JotFont.keycapLegendLarge
            }
        }
    }

    let label: String
    var size: Size = .medium
    var isPressed: Bool = false
    /// Accent ring, e.g. while recording a new shortcut.
    var isHighlighted: Bool = false

    @Environment(\.jotReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size.radius, style: .continuous)
        let drop = isPressed ? size.travel * 0.25 : size.travel

        ZStack {
            // Skirt: the side of the key, visible below the cap.
            shape
                .fill(JotColor.keySkirt)
                .offset(y: size.travel)
            // Cap face.
            shape
                .fill(LinearGradient(colors: [JotColor.keyFaceTop, JotColor.keyFace],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(shape.strokeBorder(JotColor.keyEdge, lineWidth: 0.5))
                .overlay(legend)
                .overlay(shape.strokeBorder(JotColor.tintFocus, lineWidth: isHighlighted ? 2.5 : 0)
                    .padding(-3)
                    .opacity(isHighlighted ? 1 : 0))
                .offset(y: size.travel - drop)
        }
        .frame(minWidth: size.minWidth)
        .frame(height: size.height)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.bottom, size.travel)
        .shadow(color: .black.opacity(isPressed ? 0.05 : 0.10), radius: isPressed ? 1 : 3, y: isPressed ? 0.5 : 2)
        .scaleEffect(isPressed && !reduceMotion ? 0.985 : 1)
        .animation(reduceMotion ? JotMotion.reduced : (isPressed ? JotMotion.pressDown : JotMotion.pop), value: isPressed)
        .animation(JotMotion.hover, value: isHighlighted)
        .accessibilityElement()
        .accessibilityLabel(accessibilityName)
        .accessibilityValue(isPressed ? "Pressed" : "")
    }

    @ViewBuilder private var legend: some View {
        if label == "fn" && size != .small {
            // Apple's fn key: globe bottom-left, "fn" top-right.
            ZStack {
                Text("fn")
                    .font(size.font)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                Image(systemName: "globe")
                    .font(size == .large ? .system(size: 20, weight: .regular) : .system(size: 11))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
            .foregroundStyle(JotColor.primary.opacity(0.85))
            .padding(size == .large ? 14 : 7)
        } else {
            Text(label)
                .font(size.font)
                .foregroundStyle(JotColor.primary.opacity(0.85))
                .padding(.horizontal, size == .small ? 8 : 12)
        }
    }

    private var accessibilityName: String {
        switch label {
        case "fn": return "fn key"
        case "⌃": return "Control"
        case "⌥": return "Option"
        case "⇧": return "Shift"
        case "⌘": return "Command"
        default: return label
        }
    }
}

/// Several keycaps for a shortcut like ⌃⌥Space.
struct JotKeycapRow: View {
    let keys: [String]
    var size: JotKeycap.Size = .small
    var isPressed: Bool = false
    var isHighlighted: Bool = false

    var body: some View {
        HStack(spacing: size == .small ? 4 : 8) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                JotKeycap(label: key, size: size, isPressed: isPressed, isHighlighted: isHighlighted)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
