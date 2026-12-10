import SwiftUI

/// Settings: a card over the main window, which blurs and dims behind it.
/// Opened from the sidebar's Settings row, ⌘, the menu bar and the pill's
/// menu (`JotMainState.openSettings`); closed by Esc, its ×, or a click
/// outside it. It is built the first time it opens and then kept, pages and
/// all, like the window's own pages; while it is closed its pages learn it
/// through `jotPageShown`, so a microphone test stops.
struct JotSettingsModal: View {
    @Bindable var state: JotMainState
    @Environment(\.jotReduceMotion) private var reduceMotion

    var body: some View {
        let shown = state.showsSettings
        ZStack {
            if state.settingsBuilt {
                JotModalScrim()
                    .opacity(shown ? 1 : 0)
                    .contentShape(Rectangle())
                    .onTapGesture { state.closeSettings() }
                    .ignoresSafeArea()
                GeometryReader { proxy in
                    let frame = Self.cardFrame(in: proxy)
                    JotSettingsPanel(state: state, shown: shown)
                        .frame(width: frame.width, height: frame.height)
                        .scaleEffect(shown || reduceMotion ? 1 : 0.96)
                        .opacity(shown ? 1 : 0)
                        .position(x: frame.midX, y: frame.midY)
                }
            }
        }
        .environment(\.jotPageShown, shown)
        .allowsHitTesting(shown)
        .accessibilityHidden(!shown)
        .animation(shown ? (reduceMotion ? JotMotion.reduced : JotMotion.modalIn) : JotMotion.modalOut,
                   value: shown)
    }

    /// The card at its full size when the window has room, smaller (its page
    /// scrolls) when not. It keeps the margin from the window's sides and
    /// bottom and a little room under the toolbar, and sits at the window's
    /// centre when it can, not the centre of the space under the toolbar.
    static func cardFrame(in proxy: GeometryProxy) -> CGRect {
        let margin = JotMetric.settingsCardMargin
        let underToolbar: CGFloat = 12
        let area = proxy.size
        let width = max(0, min(JotMetric.settingsCardSize.width, area.width - 2 * margin))
        let height = max(0, min(JotMetric.settingsCardSize.height, area.height - underToolbar - margin))
        let windowCentre = (area.height - proxy.safeAreaInsets.top) / 2
        let midY = min(max(underToolbar + height / 2, windowCentre), area.height - margin - height / 2)
        return CGRect(x: (area.width - width) / 2, y: midY - height / 2, width: width, height: height)
    }
}

/// The dim over the window behind the modal (which `JotBehindModal` blurs).
private struct JotModalScrim: View {
    var body: some View {
        JotColor.modalScrim.accessibilityHidden(true)
    }
}

/// The card: the sections in a sidebar, one page beside it, a × in the
/// corner. The window's surface and corners, lifted by a soft shadow.
private struct JotSettingsPanel: View {
    @Bindable var state: JotMainState
    let shown: Bool
    @Environment(\.jotReduceTransparency) private var reduceTransparency

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: JotMetric.settingsCardRadius, style: .continuous)
    }

    var body: some View {
        HStack(spacing: 0) {
            JotSettingsSidebar(selection: $state.settingsSection)
                .frame(width: JotSettingsLayout.sidebarWidth)
                .background(JotColor.modalSidebar)
            JotKeptPages(selection: state.settingsSection) { section in
                switch section {
                case .general: JotSettingsGeneral()
                case .look: JotSettingsLook()
                case .microphone: JotSettingsMicrophone(windowVisible: state.isWindowVisible)
                case .privacy: JotSettingsPrivacy()
                }
            }
            // The page's title sits level with the first section.
            .safeAreaPadding(.top, JotSettingsLayout.pageTop)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // The window's reading surface, nearly opaque over the blurred window.
        .background(reduceTransparency ? JotColor.scrimSolid : JotColor.modalSurface)
        .clipShape(shape)
        .overlay(shape.strokeBorder(JotColor.hairline, lineWidth: 1).allowsHitTesting(false))
        .overlay(alignment: .topTrailing) {
            JotCloseButton(help: "Close Settings") { state.closeSettings() }
                .padding(JotSettingsLayout.closeInset)
        }
        .background(escape)
        .shadow(color: JotColor.modalShadow, radius: 40, y: 18)
        // Out of the key-view loop while closed.
        .disabled(!shown)
        .contentShape(shape)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings")
        .accessibilityAddTraits(.isModal)
    }

    /// Esc closes Settings (a shortcut being recorded takes Esc first).
    private var escape: some View {
        Button("") { state.closeSettings() }
            .keyboardShortcut(.cancelAction)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
    }
}

// MARK: - Sidebar

/// The sections, and at the bottom, small, the version and credits.
private struct JotSettingsSidebar: View {
    @Binding var selection: JotSettingsSection

    @Namespace private var ns
    @Environment(\.jotReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(JotSettingsSection.allCases) { section in
                JotSidebarRow(title: section.title, symbol: section.symbol, id: section,
                              isSelected: selection == section, ns: ns) { selection = section }
            }
            Spacer(minLength: 16)
            JotSettingsAboutLine()
        }
        .jotSidebarLozenge(selection: selection, in: ns, reduceMotion: reduceMotion)
        .padding(.horizontal, 12)
        .padding(.top, JotSettingsLayout.sidebarTop)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings sections")
    }
}

/// "Jott 0.3.0" and a Credits link that shows who made the engines.
private struct JotSettingsAboutLine: View {
    @Environment(JotServices.self) private var services
    @State private var showingCredits = false
    @State private var hovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Jott \(services.settings.appVersion)")
                .foregroundStyle(JotColor.tertiary)
                .textSelection(.enabled)
            Button("Credits") { showingCredits.toggle() }
                .buttonStyle(.plain)
                .foregroundStyle(hovered ? JotColor.primary : JotColor.secondary)
                .onHover { hovered = $0 }
                .popover(isPresented: $showingCredits, arrowEdge: .trailing) {
                    Text(services.settings.speechModelCredit + " All MIT License.")
                        .font(JotFont.meta)
                        .foregroundStyle(JotColor.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: 260, alignment: .leading)
                        .padding(16)
                }
        }
        .font(JotFont.make(.small))
        .padding(.leading, JotSidebarRow<JotSettingsSection>.inset)
    }
}
