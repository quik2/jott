import AppKit
import SwiftUI

// The island's shared parts: rows with the one sliding highlight, toggles,
// the segmented control, key caps, app icons and the example sentences.

private struct IslandListKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

extension EnvironmentValues {
    /// The top list's highlight lives in this namespace (it slides between rows).
    var islandList: Namespace.ID? {
        get { self[IslandListKey.self] }
        set { self[IslandListKey.self] = newValue }
    }
}

/// One row: optional lead (icon), one or two lines, a trailing part. The
/// top list's rows share one highlight that springs between them; rows
/// inside a row opened in place light up on their own.
struct IslandRow<Lead: View, Trail: View>: View {
    @Bindable var model: IslandModel
    var key: String
    var title: Text
    var subtitle: Text?
    /// Part of the top list (arrows, the sliding highlight).
    var top = true
    var compact = false
    var hideHighlight = false
    var action: () -> Void
    @ViewBuilder var lead: () -> Lead
    @ViewBuilder var trail: () -> Trail
    @Environment(\.islandList) private var ns
    @State private var hovered = false

    var body: some View {
        let lit = top ? model.highlight == key : hovered
        Button {
            if top { model.highlight = key }
            action()
        } label: {
            content(lit: lit)
        }
        .buttonStyle(IslandPlainButtonStyle())
        .onHover { inside in
            if top { if inside { model.highlight = key } } else { hovered = inside }
        }
    }

    /// A real button (so a press, Return, VoiceOver and AXPress all run the
    /// row's action), drawn as the row.
    private func content(lit: Bool) -> some View {
        HStack(spacing: 10) {
            lead()
            VStack(alignment: .leading, spacing: 1) {
                title.font(IslandFont.body).foregroundStyle(IslandPalette.fg).lineLimit(2)
                    .frame(minHeight: 18, alignment: .leading)
                if let subtitle {
                    subtitle.font(IslandFont.small).foregroundStyle(IslandPalette.fg2).lineLimit(1)
                        .frame(minHeight: 15, alignment: .leading)
                }
            }
            Spacer(minLength: 8)
            trail().environment(\.islandRowLit, lit)
        }
        .padding(.leading, 12)
        .padding(.trailing, 9)
        .padding(.vertical, subtitle == nil ? 0 : 8)
        .frame(minHeight: compact ? 32 : 36)
        .contentShape(Rectangle())
        .background { highlight(lit && !hideHighlight) }
    }

    @ViewBuilder private func highlight(_ on: Bool) -> some View {
        if on {
            let shape = RoundedRectangle(cornerRadius: IslandMetric.rowRadius, style: .continuous).fill(IslandPalette.sel)
            if top, let ns {
                shape.matchedGeometryEffect(id: "highlight", in: ns)
            } else {
                shape
            }
        }
    }
}

private struct IslandRowLitKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// The row is highlighted (its hint shows).
    var islandRowLit: Bool {
        get { self[IslandRowLitKey.self] }
        set { self[IslandRowLitKey.self] = newValue }
    }
}

/// "Paste ↵": shows while its row is lit, after 60 ms.
struct IslandHint: View {
    var verb: String
    @Environment(\.islandRowLit) private var lit

    var body: some View {
        HStack(spacing: 6) {
            Text(verb).font(IslandFont.small).foregroundStyle(IslandPalette.fg2)
            IslandKbd(label: "\u{21B5}")
        }
        .opacity(lit ? 1 : 0)
        .animation(lit ? .easeOut(duration: 0.12).delay(0.06) : .linear(duration: 0.06), value: lit)
    }
}

/// A key cap: 11 pt on white .12, radius 6.
struct IslandKbd: View {
    var label: String
    var body: some View {
        Text(label)
            .font(IslandFont.small)
            .foregroundStyle(IslandPalette.fg)
            .fixedSize()
            .padding(.horizontal, 5)
            .frame(minWidth: 18, minHeight: 18)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.12)))
    }
}

/// The check on a chosen row.
struct IslandCheck: View {
    var on: Bool
    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(IslandPalette.fg)
            .opacity(on ? 1 : 0)
            .animation(.easeOut(duration: 0.18), value: on)
            .frame(width: 18)
    }
}

/// 32×18 switch: white .16 off, teal on; the knob springs. Drawing only:
/// the row it sits in is the button that flips it.
struct IslandToggle: View {
    var on: Bool

    var body: some View {
        Capsule(style: .continuous)
            .fill(on ? IslandPalette.toggleOn : Color.white.opacity(0.16))
            .frame(width: 32, height: 18)
            .overlay(alignment: .leading) {
                Circle().fill(.white).frame(width: 14, height: 14)
                    .shadow(color: .black.opacity(0.35), radius: 1.5, y: 1)
                    .offset(x: on ? 16 : 2)
                    .animation(.timingCurve(0.3, 1.35, 0.5, 1, duration: 0.34), value: on)
            }
            .animation(.easeOut(duration: 0.2), value: on)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityValue(on ? "On" : "Off")
    }
}

/// The segmented control: a track with a thumb that slides on a spring.
struct IslandSegmented: View {
    var options: [String]
    var selected: Int
    var width: CGFloat = 240
    var disabled: Set<Int> = []
    var pick: (Int) -> Void
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { i in
                Text(options[i])
                    .font(IslandFont.body)
                    .foregroundStyle(i == selected ? IslandPalette.fg : IslandPalette.fg2)
                    .opacity(disabled.contains(i) ? 0.45 : 1)
                    .frame(maxWidth: .infinity, minHeight: 24)
                    .background {
                        if i == selected {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.white.opacity(0.13))
                                .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.12), .clear], startPoint: .top, endPoint: .center), lineWidth: 0.5))
                                .matchedGeometryEffect(id: "thumb", in: ns)
                        }
                    }
                    .contentShape(Rectangle())
                    .islandButton(options[i]) { if !disabled.contains(i) { pick(i) } }
                    .accessibilityAddTraits(i == selected ? .isSelected : [])
            }
        }
        .padding(2)
        .frame(width: width, height: 28)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.06)))
        .animation(IslandMotion.segment, value: selected)
    }
}

/// An app's icon, cached (asked for each frame by the rows).
@MainActor
enum IslandIcons {
    private static var cache: [String: NSImage] = [:]
    static func icon(for bundleID: String) -> NSImage? {
        if let i = cache[bundleID] { return i }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let i = NSWorkspace.shared.icon(forFile: url.path)
        cache[bundleID] = i
        return i
    }
}

struct IslandAppIcon: View {
    var bundleID: String?
    var size: CGFloat = 16

    var body: some View {
        if let id = bundleID, let image = IslandIcons.icon(for: id) {
            Image(nsImage: image).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(Color.white.opacity(0.14)).frame(width: size, height: size)
        }
    }
}

/// An SF Symbol at the island's icon size, in the second ink.
struct IslandGlyph: View {
    var symbol: String
    var size: CGFloat = 14
    var color: Color = IslandPalette.fg2
    var body: some View {
        Image(systemName: symbol).font(.system(size: size, weight: .regular))
            .foregroundStyle(color).frame(width: 18, height: 18)
    }
}

/// The same sentence in a style: the style never changes words, only
/// capitals and the closing mark. The characters that differ from Formal
/// are tinted teal; a dropped mark underlines the letter before it.
enum IslandSample {
    static let here = "Yes please, Saturday morning works for me."

    static func sentence(for kind: AppKind) -> String {
        switch kind {
        case .personal: return "Sounds good, I\u{2019}ll send it over tonight."
        case .work: return "Can we move the launch review to Thursday?"
        case .email: return "Thanks, I\u{2019}ll send the deck over by Friday."
        case .aiAndCode: return "Add a spring to the selection highlight."
        case .other: return "Pick up oat milk, coffee filters and batteries."
        }
    }

    static func styled(_ s: String, _ style: DictationStyle) -> String {
        var out = s
        if style != .formal, let last = out.last, ".?!".contains(last) { out.removeLast() }
        if style == .veryCasual, let first = out.first { out = first.lowercased() + out.dropFirst() }
        return out
    }

    static func tinted(_ s: String, _ style: DictationStyle) -> AttributedString {
        let styled = Array(styled(s, style)), formal = Array(s)
        var out = AttributedString()
        let dropped = formal.count > styled.count
        for (i, c) in styled.enumerated() {
            var a = AttributedString(String(c))
            if c != formal[i] { a.foregroundColor = IslandPalette.teal.opacity(0.85) }
            if dropped, i == styled.count - 1 {
                a.underlineStyle = .single
                a.underlineColor = NSColor(IslandPalette.teal).withAlphaComponent(0.7)
            }
            out += a
        }
        return out
    }
}

extension Text {
    /// Two parts in two inks ("Slack" "· Casual").
    static func two(_ a: String, _ b: String, first: Color? = nil, second: Color = IslandPalette.fg2) -> Text {
        var x = AttributedString(a)
        if let first { x.foregroundColor = first }
        var y = AttributedString(b)
        y.foregroundColor = second
        return Text(x + y)
    }

    /// `text` with the words of `query` in bold white (the prototype's mark()).
    static func marked(_ text: String, query: String) -> Text {
        let ranges = IslandSearch.boldRanges(in: text, for: query)
        guard !ranges.isEmpty else { return Text(text) }
        var a = AttributedString(text)
        for r in ranges {
            if let lo = AttributedString.Index(r.lowerBound, within: a), let hi = AttributedString.Index(r.upperBound, within: a) {
                a[lo..<hi].font = .system(size: 13, weight: .semibold)
                a[lo..<hi].foregroundColor = .white
            }
        }
        return Text(a)
    }

    /// `text` with `bold` (once) in bold white.
    static func bolding(_ text: String, _ bold: String?) -> Text {
        guard let bold, let r = text.range(of: bold) else { return Text(text) }
        var a = AttributedString(text)
        if let lo = AttributedString.Index(r.lowerBound, within: a), let hi = AttributedString.Index(r.upperBound, within: a) {
            a[lo..<hi].font = .system(size: 13, weight: .semibold)
            a[lo..<hi].foregroundColor = .white
        }
        return Text(a)
    }
}

/// "9:42 AM", "Yesterday", "Mon", "Mar 3".
enum IslandTime {
    static func label(_ date: Date, now: Date) -> String {
        let cal = Calendar.current
        if cal.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        if let y = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(date, inSameDayAs: y) { return "Yesterday" }
        if let days = cal.dateComponents([.day], from: date, to: now).day, days < 7 {
            return date.formatted(.dateTime.weekday(.abbreviated))
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// A thin line between groups.
struct IslandSeparator: View {
    var body: some View {
        Rectangle().fill(IslandPalette.hair).frame(height: 1).padding(.horizontal, 12).padding(.vertical, 4)
    }
}

/// A quiet 11 pt label over a group ("You said").
struct IslandHeader: View {
    var text: String
    var first = false
    var body: some View {
        Text(text).font(IslandFont.small).foregroundStyle(IslandPalette.fg2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: first ? 4 : 8, leading: 12, bottom: 6, trailing: 12))
    }
}

/// A plain line that is not a row (a note, "Nothing for …").
struct IslandPlain: View {
    var text: String
    var dim = true
    var body: some View {
        Text(text).font(IslandFont.body).foregroundStyle(dim ? IslandPalette.fg2 : IslandPalette.fg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 9)
    }
}

/// A row's chevron (turns over when the row is open).
struct IslandChevron: View {
    var open: Bool
    var body: some View {
        Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
            .foregroundStyle(IslandPalette.fg2)
            .rotationEffect(.degrees(open ? 180 : 0))
            .animation(.timingCurve(0.3, 1.2, 0.5, 1, duration: 0.32), value: open)
    }
}

/// What opens below a row (its content fades in once the space has grown).
struct IslandExpansion<Content: View>: View {
    var open: Bool
    var indent: CGFloat = 14
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            if open {
                content()
                    .padding(.leading, indent)
                    .transition(.island())
            }
        }
        .clipped()
    }
}

/// No look of its own: the label is the control, a press dims it a touch.
struct IslandPlainButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

extension View {
    /// This view as a real button: a click, Return, VoiceOver and AXPress
    /// all run `action`.
    func islandButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { self }
            .buttonStyle(IslandPlainButtonStyle())
            .accessibilityLabel(label)
    }
}
