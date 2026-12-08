import SwiftUI

// The Settings modal's few building blocks (the main window's Writing page
// uses them too). Every setting is one
// `JotSettingsRow` (a title, at most one short line under it, the control on
// the right) inside a `JotSettingsGroup` card. Rarely used rows go behind
// `JotSettingsAdvanced`.

// MARK: - Page

/// One Settings section: the shared page frame (`JotPage`), its groups
/// stacked with one gap.
struct JotSettingsPage<Content: View>: View {
    let section: JotSettingsSection
    @ViewBuilder var content: Content

    var body: some View {
        JotPage(title: section.title) {
            VStack(alignment: .leading, spacing: JotSettingsLayout.groupGap) { content }
                .padding(.top, JotLayout.headerGap)
        }
        .scrollEdgeEffectHidden(true, for: .all)
    }
}

enum JotSettingsLayout {
    /// Space between two groups on a page.
    static let groupGap: CGFloat = 28
    /// The Settings sidebar is narrower than the main window's.
    static let sidebarWidth: CGFloat = 200
    /// Room above the first section, and above a page's title, inside the card.
    static let sidebarTop: CGFloat = 20
    static let pageTop: CGFloat = 26
    /// The ×, from the card's top right corner.
    static let closeInset: CGFloat = 14
}

// MARK: - Group and row

/// A card of rows, with an optional small heading above it and an optional
/// one-line note under it.
struct JotSettingsGroup<Content: View>: View {
    var title: String?
    var footer: String?
    @ViewBuilder var content: Content

    init(_ title: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title)
                    .eyebrowStyle()
                    .padding(.leading, 2)
                    .accessibilityAddTraits(.isHeader)
            }
            JotSettingsCard { content }
            if let footer {
                Text(footer)
                    .font(JotFont.make(.small))
                    .foregroundStyle(JotColor.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2)
            }
        }
    }
}

/// The card itself. Rows pad 14 vertically; with these 8 the card's own
/// inset is the shared card padding at the top and bottom.
struct JotSettingsCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .padding(.vertical, JotMetric.cardPaddingV - JotSettingsRow<EmptyView>.verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .jotSurface()
    }
}

struct JotSettingsRow<Control: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var control: Control

    init(_ title: String, subtitle: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.subtitle = subtitle
        self.control = control()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(JotFont.rowEmphasis).foregroundStyle(JotColor.primary)
                if let subtitle {
                    Text(subtitle).font(JotFont.meta).foregroundStyle(JotColor.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentTransition(.opacity)
                }
            }
            // The words take the room they need before the gap does.
            .layoutPriority(1)
            Spacer(minLength: 12)
            // Controls keep their size; the words wrap around them.
            control
                .fixedSize()
                .layoutPriority(2)
        }
        .padding(.horizontal, JotMetric.cardPaddingH)
        .padding(.vertical, Self.verticalPadding)
        .frame(minHeight: 60)
        .accessibilityElement(children: .contain)
    }

    static var verticalPadding: CGFloat { 14 }
}

struct JotSettingsDivider: View {
    var body: some View {
        Rectangle().fill(JotColor.hairline).frame(height: 0.5).padding(.horizontal, JotMetric.cardPaddingH)
    }
}

// MARK: - Advanced

/// A quiet "Advanced" heading that opens a card of rarely used rows.
struct JotSettingsAdvanced<Content: View>: View {
    @ViewBuilder var content: Content
    @State private var expanded: Bool
    @State private var hovered = false

    init(expanded: Bool = false, @ViewBuilder content: () -> Content) {
        _expanded = State(initialValue: expanded)
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withJotAnimation(JotMotion.gentle) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text("Advanced").eyebrowStyle()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(JotColor.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .padding(.leading, 2)
                .padding(.vertical, 4)
                .opacity(hovered ? 1 : 0.85)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
            .accessibilityLabel("Advanced")
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityHint(expanded ? "Hides rarely used settings" : "Shows rarely used settings")

            if expanded {
                JotSettingsCard { content }
                    .transition(.opacity.combined(with: .offset(y: -4)))
            }
        }
    }
}

// MARK: - Controls

extension View {
    /// A native pop-up button in the Settings rows' size.
    func jotMenuPicker(_ label: String) -> some View {
        labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.large)
            .font(JotFont.button)
            .fixedSize()
            .accessibilityLabel(label)
    }

    /// A native segmented control in the Settings rows' size.
    func jotSegmentedPicker(_ label: String) -> some View {
        labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.large)
            .font(JotFont.button)
            .fixedSize()
            .accessibilityLabel(label)
    }
}

/// The app's switch, labelled for VoiceOver.
struct JotSettingsSwitch: View {
    let label: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle("", isOn: $isOn)
            .toggleStyle(JotBubbleToggleStyle())
            .accessibilityLabel(label)
    }
}

extension SettingsStoring {
    /// A binding through the existential, so any conformer works.
    func binding<V>(_ keyPath: ReferenceWritableKeyPath<any SettingsStoring, V>) -> Binding<V> {
        let s: any SettingsStoring = self
        return Binding(get: { s[keyPath: keyPath] }, set: { s[keyPath: keyPath] = $0 })
    }
}
