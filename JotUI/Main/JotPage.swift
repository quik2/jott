import SwiftUI

/// The frame every section shares: one scroll view, one column, one header.
/// Because every page is built from this, the title sits at exactly the same
/// place on Home, Dictionary, Style and Settings, in every data state.
struct JotPage<Content: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var content: Content

    @State private var viewport: CGFloat = 0
    @State private var position = ScrollPosition(edge: .top)
    @State private var atTop = true

    private static var topPadding: CGFloat { 6 }
    private static var bottomPadding: CGFloat { 44 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                        .font(JotFont.title)
                        .foregroundStyle(JotColor.primary)
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(subtitle)
                            .font(JotFont.lead)
                            .foregroundStyle(JotColor.secondary)
                            .contentTransition(.opacity)
                    }
                }
                content
            }
            // At least the visible height, so an empty state can centre itself
            // in the space under the cards with spacers.
            .frame(maxWidth: JotLayout.contentWidth,
                   minHeight: max(0, viewport - Self.topPadding - Self.bottomPadding), alignment: .topLeading)
            .padding(.horizontal, JotLayout.margin)
            .padding(.top, Self.topPadding)
            .padding(.bottom, Self.bottomPadding)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .scrollContentBackground(.hidden)
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGFloat.self, of: {
            $0.containerSize.height - $0.contentInsets.top - $0.contentInsets.bottom
        }, action: { _, height in viewport = height })
        // The window's toolbar inset grows in as the window opens. A long page
        // lags behind it and ends a couple of points down, so the title would
        // sit lower on Home than on the other pages. A page at rest at its top
        // stays at its top while the inset changes.
        .onScrollGeometryChange(for: Bool.self, of: { $0.contentOffset.y + $0.contentInsets.top < 4 },
                                action: { _, top in atTop = top })
        .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentInsets.top }, action: { _, _ in
            guard atTop else { return }
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { position.scrollTo(edge: .top) }
        })
    }
}

/// Shared page grid.
enum JotLayout {
    static let margin: CGFloat = 44
    static let contentWidth: CGFloat = 780
    /// Rows are inset so their hover highlight can bleed past the text edge.
    static let rowInset: CGFloat = 12
    /// Space between a page's header and its first card.
    static let headerGap: CGFloat = 26
    /// Space above a section heading ("History", "Your words").
    static let sectionGap: CGFloat = 36
}

/// A section heading with an optional trailing control on the same line.
struct JotSectionHeader<Trailing: View>: View {
    let title: String
    var count: Int?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(JotFont.make(.heading, .bold))
                    .foregroundStyle(JotColor.primary)
                    .accessibilityAddTraits(.isHeader)
                if let count {
                    Text("\(count)")
                        .font(JotFont.make(.body, .semibold))
                        .foregroundStyle(JotColor.tertiary)
                        .contentTransition(.numericText())
                }
            }
            Spacer(minLength: 16)
            trailing
        }
        // Same height with or without the search field beside it.
        .frame(minHeight: 34)
    }
}
