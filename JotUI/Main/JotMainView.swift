import SwiftUI

/// Root of the main window: sidebar + one detail page, and Settings as a
/// modal over both.
struct JotMainView: View {
    @Environment(JotServices.self) private var services
    @Bindable var state: JotMainState
    @State private var columns: NavigationSplitViewVisibility = .all

    // This body reads nothing that changes with the page, so switching pages
    // never rebuilds the toolbar: AppKit relaying out its toolbar (and
    // reshaping the window's content around it) was a large part of every
    // switch. The page, the toast and the sidebar each observe only what
    // they show.
    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            JotSidebar(selection: $state.section) { state.openSettings() }
                .navigationSplitViewColumnWidth(JotMetric.sidebarWidth)
        } detail: {
            JotDetailPage(state: state)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(JotColor.surface.ignoresSafeArea())
                .overlay(alignment: .bottom) { JotToastLayer(state: state) }
                .toolbar {
                    // Pushed to the trailing edge on every page.
                    ToolbarSpacer(.flexible)
                    ToolbarItem { JotAppearanceMenu() }
                }
                // No page shows a title. Set and removed here, once, rather
                // than by each page, so the toolbar is the same on every page.
                .navigationTitle("")
                .toolbar(removing: .title)
        }
        .background(JotBackdrop())
        .background(keyboardShortcuts)
        .modifier(JotBehindModal(state: state))
        .overlay { JotSettingsModal(state: state) }
        .onAppear { state.attach(history: services.history) }
        .onDisappear { state.commitPendingDeletes() }
        .modifier(JotReduceMotionRoot())
    }

    /// ⌘1–3 switch pages; ⌘F focuses search; ⌘, opens Settings. Hidden
    /// buttons so they work in any host without menu items.
    private var keyboardShortcuts: some View {
        ZStack {
            ForEach(Array(JotSection.allCases.enumerated()), id: \.offset) { i, section in
                Button("") { state.section = section }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
            }
            Button("") { state.searchFocusRequest += 1 }
                .keyboardShortcut("f", modifiers: .command)
            Button("") { state.openSettings() }
                .keyboardShortcut(",", modifiers: .command)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

/// Home, Dictionary and Writing, each kept once opened (`JotKeptPages`).
private struct JotDetailPage: View {
    @Bindable var state: JotMainState

    var body: some View {
        JotKeptPages(selection: state.section) { section in
            switch section {
            case .home: JotHomeView(state: state)
            case .dictionary: JotDictionaryView(state: state)
            case .writing: JotWritingView()
            }
        }
    }
}

/// While Settings is up the window behind it takes no clicks, keys or
/// shortcuts and is hidden from VoiceOver, like a window behind a sheet. Its
/// own view, so the root's body (and the toolbar) never reads the flag.
private struct JotBehindModal: ViewModifier {
    let state: JotMainState

    func body(content: Content) -> some View {
        content
            .blur(radius: state.showsSettings ? 14 : 0)
            .disabled(state.showsSettings)
            .accessibilityHidden(state.showsSettings)
    }
}

private struct JotToastLayer: View {
    let state: JotMainState

    var body: some View {
        ZStack {
            if let toast = state.toast {
                JotToastView(toast: toast) { state.undoDelete() }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .id(toast.id)
            }
        }
        .padding(.bottom, 22)
    }
}

// MARK: - Sidebar

/// Home, Dictionary and Writing, then at the bottom Settings (which opens the
/// Settings modal and never takes the selection) and the privacy line.
struct JotSidebar: View {
    @Binding var selection: JotSection
    let openSettings: () -> Void

    @Namespace private var ns
    @Environment(\.jotReduceMotion) private var reduceMotion

    /// The Settings row's id in the lozenge's namespace; never selected.
    private static let settingsID = "settings"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(JotSection.allCases) { section in
                JotSidebarRow(title: section.title, symbol: section.symbol, id: section.rawValue,
                              isSelected: selection == section, ns: ns) { selection = section }
            }
            Spacer(minLength: 16)
            JotSidebarRow(title: "Settings", symbol: "gearshape", id: Self.settingsID,
                          isSelected: false, ns: ns, action: openSettings)
                .help("Open Settings (\u{2318},)")
            privacyLine
                .padding(.top, 10)
        }
        .jotSidebarLozenge(selection: selection.rawValue, in: ns, reduceMotion: reduceMotion)
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sections")
    }

    /// Lock in the icon column, words in the label column.
    private var privacyLine: some View {
        HStack(spacing: JotSidebarRow<String>.iconGap) {
            Image(systemName: "lock.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(JotColor.ink)
                .frame(width: JotSidebarRow<String>.iconWidth)
            Text("On this Mac only")
                .font(JotFont.meta)
                .foregroundStyle(JotColor.secondary)
                .lineLimit(1)
        }
        .padding(.leading, JotSidebarRow<String>.inset)
        .help("Jott transcribes on this Mac. Nothing you say is sent anywhere.")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("On this Mac only. Nothing you say leaves this Mac.")
    }
}

/// Light, Dark or System for Jott's windows, from one toolbar button at the
/// top right. The icon shows the current setting; the menu checks it.
/// The same `windowAppearance` setting the windows follow.
struct JotAppearanceMenu: View {
    @Environment(JotServices.self) private var services

    var body: some View {
        let settings = services.settings
        Menu {
            Picker("Appearance", selection: Binding(get: { settings.windowAppearance },
                                                    set: { settings.windowAppearance = $0 })) {
                ForEach(JotWindowAppearance.menuOrder) { option in
                    Label(option.title, systemImage: option.symbol).tag(option)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Label("Appearance", systemImage: settings.windowAppearance.symbol)
        }
        .menuIndicator(.hidden)
        .help("Appearance")
        .accessibilityLabel("Appearance")
        .accessibilityValue(settings.windowAppearance.title)
    }
}
