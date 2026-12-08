import SwiftUI

// What the main window and the Settings modal share: a sidebar of rows
// under one sliding lozenge, and pages that are built once and kept.

// MARK: - Kept pages

/// The pages of a window. Each is built the first time it is opened and then
/// kept, and switching only changes which one shows. Building a page on
/// every switch cost far more than a frame, and any view put into or taken
/// out of a window makes AppKit rebuild and relay out its toolbar too. A page
/// that is not shown is invisible, disabled (out of the key-view loop) and
/// hidden from VoiceOver, and learns it through `jotPageShown`, so anything
/// that must only run while seen (a microphone test, the access check) stops.
struct JotKeptPages<Section: Hashable & Identifiable & CaseIterable, Page: View>: View
where Section.AllCases: RandomAccessCollection {
    let selection: Section
    @ViewBuilder let page: (Section) -> Page

    /// False when the whole set is out of sight (Settings closed).
    @Environment(\.jotPageShown) private var containerShown
    /// The page on screen. Follows `selection`, always without animation.
    @State private var shown: Section
    @State private var opened: Set<Section>

    init(selection: Section, @ViewBuilder page: @escaping (Section) -> Page) {
        self.selection = selection
        self.page = page
        _shown = State(initialValue: selection)
        _opened = State(initialValue: [selection])
    }

    var body: some View {
        // The surface never animates. A page swap that cross-fades would take
        // the surface with it, and two half-faded layers leave the window
        // see-through for a moment: a flash of whatever is behind it. So the
        // swap itself is instant, whoever changes the section and however,
        // and only the arriving page's content eases in.
        ZStack {
            ForEach(Section.allCases) { section in
                if opened.contains(section) {
                    let isShown = section == shown
                    page(section)
                        .modifier(JotPageEntrance(isShown: isShown))
                        .environment(\.jotPageShown, isShown && containerShown)
                        .disabled(!isShown)
                        .allowsHitTesting(isShown)
                        .accessibilityHidden(!isShown)
                        .zIndex(isShown ? 1 : 0)
                }
            }
        }
        .onChange(of: selection) { _, section in
            // The split view cross-fades its whole detail column, surface included,
            // if the page changes inside an animated transaction. Changing the page
            // here, in a transaction of its own with animation off, keeps the swap
            // instant no matter how the selection was set.
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) {
                opened.insert(section)
                shown = section
            }
        }
    }
}

extension EnvironmentValues {
    /// False while the page this view is on is kept but not shown (a window
    /// keeps every page it has opened, Settings keeps its pages while
    /// closed). Anything that should run only while it can be seen checks
    /// this as well as appearing.
    @Entry var jotPageShown: Bool = true
}

/// The arriving page's content fades up a few points over the surface. The
/// surface itself is outside this, so the window never changes opacity. A
/// page being left disappears at once. The rise is drawn, not laid out
/// (`visualEffect`): a laid-out offset moves every view's frame on every
/// frame of the entrance, so each row's hover area, tooltip and size reader
/// would be recomputed 120 times a second.
private struct JotPageEntrance: ViewModifier {
    let isShown: Bool
    /// False until the page is first on screen, so a new page eases in too.
    @State private var appeared = false
    @Environment(\.jotReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let visible = isShown && appeared
        let rise: CGFloat = visible || reduceMotion ? 0 : 6
        content
            .opacity(visible ? 1 : 0)
            .visualEffect { effect, _ in effect.offset(y: rise) }
            .animation(visible ? .easeOut(duration: reduceMotion ? 0.12 : 0.2) : nil, value: visible)
            .onAppear { appeared = true }
    }
}

// MARK: - Sidebar

extension View {
    /// One lozenge for the life of the window. It takes the frame of whichever
    /// row is selected and slides there, instead of one being torn down and
    /// another built (and the glass re-forming) on every switch. Put it on the
    /// stack that holds the rows.
    func jotSidebarLozenge<ID: Hashable>(selection: ID, in ns: Namespace.ID, reduceMotion: Bool) -> some View {
        background {
            Capsule().fill(JotColor.tintSelection)
                .glassEffect(.regular, in: Capsule())
                .matchedGeometryEffect(id: selection, in: ns, properties: .frame, isSource: false)
        }
        // Scoped to the sidebar, so the detail page is not swept into it.
        .animation(JotMotion.pick(JotMotion.snappy, reduceMotion: reduceMotion), value: selection)
    }
}

/// One sidebar row: icon column, label. Selection shows as the lozenge, the
/// filled icon and its colour; the label never changes weight, so nothing
/// changes width. A row without an `id` in the namespace (Settings in the
/// main window, which opens the modal) never wears the lozenge.
struct JotSidebarRow<ID: Hashable>: View {
    let title: String
    let symbol: String
    let id: ID
    let isSelected: Bool
    let ns: Namespace.ID
    let action: () -> Void

    @State private var hovered = false
    @State private var bounce = 0

    static var inset: CGFloat { 12 }
    static var iconWidth: CGFloat { 22 }
    static var iconGap: CGFloat { 11 }

    var body: some View {
        Button {
            if !isSelected { bounce += 1 }
            action()
        } label: {
            HStack(spacing: Self.iconGap) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .symbolVariant(isSelected ? .fill : .none)
                    .symbolEffect(.bounce, value: JotPlayful.enabled ? bounce : 0)
                    .frame(width: Self.iconWidth)
                    .foregroundStyle(isSelected ? JotColor.ink : JotColor.secondary)
                Text(title)
                    .font(JotFont.row)
                    .lineLimit(1)
                    .foregroundStyle(JotColor.primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Self.inset)
            .frame(height: JotMetric.sidebarRowHeight)
            .background {
                if hovered && !isSelected {
                    Capsule().fill(JotColor.hover)
                }
            }
            // Where the sidebar's selection lozenge goes when this row is selected.
            .matchedGeometryEffect(id: id, in: ns, properties: .frame, isSource: true)
            .contentShape(Capsule())
        }
        .buttonStyle(JotBubblePress(scale: 0.96))
        .onHover { hovered = $0 }
        .animation(JotMotion.hover, value: hovered)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
