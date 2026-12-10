import AppKit
import SwiftUI

// AppKit window hosts, matching how the app already presents windows
// (NSWindow + hosting). Jott is an ordinary Dock app: closing a window only
// hides it, Jott keeps running in the Dock and the menu bar, and clicking the
// Dock icon brings the main window back (AppDelegate.applicationShouldHandleReopen).

/// The main window: unified toolbar, transparent titlebar, collapsible sidebar.
@MainActor
final class JotMainWindowController: NSWindowController, NSWindowDelegate {
    let state = JotMainState()
    private let services: JotServices
    private var appearance: JotWindowAppearanceBinding?

    init(services: JotServices) {
        self.services = services
        let root = JotMainView(state: state).environment(services)

        let hosting = NSHostingController(rootView: root)
        hosting.sceneBridgingOptions = [.toolbars, .title]
        // The window owns its size (`contentMinSize` below). Left to size the
        // window from its content, the hosting view measured the whole page
        // again after every update, however small: dozens of times a second
        // while the Settings level meter moves.
        hosting.sizingOptions = []
        Self.stopContentSizing(hosting.view, root)

        let window = JotWindowHooks.makeWindow(NSRect(origin: .zero, size: JotMetric.mainDefaultSize),
                                                 [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView])
        window.contentViewController = hosting
        window.title = "Jott"
        window.titlebarAppearsTransparent = true
        // Translucent: what's behind the window shows through the backdrop.
        window.isOpaque = false
        window.backgroundColor = .clear
        window.toolbarStyle = .unified
        window.contentMinSize = JotMetric.mainMinSize
        window.setContentSize(JotMetric.mainDefaultSize)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("JotMainWindow")
        window.collectionBehavior.insert(.fullScreenPrimary)
        if window.frame.origin == .zero { window.center() }
        super.init(window: window)
        window.delegate = self
        appearance = JotWindowAppearanceBinding(window: window, settings: services.settings)
        state.onSettingsShownChange = { [weak self] shown in self?.fitForSettings(shown) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// The hosting view's own min, ideal and max size constraints, which it
    /// recomputes after every update by measuring the whole window content.
    static func stopContentSizing<V: View>(_ view: NSView, _: V) {
        (view as? NSHostingView<V>)?.sizingOptions = []
    }

    /// Brings the window forward. Naming a page also closes Settings, so the
    /// page is what shows.
    func show(section: JotSection? = nil) {
        if let section {
            state.section = section
            state.closeSettings()
        }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        if JotWindowHooks.activatesOnShow { NSApp.activate() }
        state.isWindowVisible = true
    }

    /// Every way into Settings: the window comes forward on whatever page it
    /// shows, with the modal over it.
    func showSettings(section: JotSettingsSection? = nil) {
        show()
        state.openSettings(section)
    }

    // MARK: Room for Settings

    /// The window's frame before Settings grew it, put back when Settings
    /// closes if the window was not moved or resized meanwhile.
    private var frameBeforeSettings: NSRect?
    private var frameForSettings: NSRect?

    /// While Settings is up the window keeps room for the card at least at
    /// `mainMinSizeWithSettings`; a smaller window grows (about its centre,
    /// within the screen) to show the card at full size.
    private func fitForSettings(_ shown: Bool) {
        guard let window else { return }
        guard shown else {
            window.contentMinSize = JotMetric.mainMinSize
            if let before = frameBeforeSettings, let grown = frameForSettings,
               abs(window.frame.minX - grown.minX) + abs(window.frame.maxY - grown.maxY)
                + abs(window.frame.width - grown.width) + abs(window.frame.height - grown.height) < 2 {
                resize(window, to: before)
            }
            frameBeforeSettings = nil
            frameForSettings = nil
            return
        }
        window.contentMinSize = JotMetric.mainMinSizeWithSettings
        let chrome = window.frame.height - window.contentLayoutRect.height
        let card = JotMetric.settingsCardSize, margin = JotMetric.settingsCardMargin
        let wanted = NSSize(width: max(window.frame.width, card.width + 2 * margin),
                            height: max(window.frame.height, card.height + 2 * margin + chrome))
        guard wanted != window.frame.size else { return }
        var frame = window.frame.insetBy(dx: (window.frame.width - wanted.width) / 2,
                                         dy: (window.frame.height - wanted.height) / 2)
        if let screen = (window.screen ?? NSScreen.main)?.visibleFrame {
            frame.size.width = min(frame.width, screen.width)
            frame.size.height = min(frame.height, screen.height)
            frame.origin.x = min(max(frame.minX, screen.minX), screen.maxX - frame.width)
            frame.origin.y = min(max(frame.minY, screen.minY), screen.maxY - frame.height)
        }
        frameBeforeSettings = window.frame
        frameForSettings = frame
        resize(window, to: frame)
    }

    private func resize(_ window: NSWindow, to frame: NSRect) {
        guard window.isVisible, !JotMotionOverride.reduceMotion else {
            window.setFrame(frame, display: true)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().setFrame(frame, display: true)
        }
    }

    func windowWillClose(_ notification: Notification) {
        state.isWindowVisible = false
        state.closeSettings()
        state.commitPendingDeletes()
    }

    /// Minimised, hidden or completely covered counts as not visible.
    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window else { return }
        state.isWindowVisible = window.isVisible && window.occlusionState.contains(.visible)
    }
}

/// The first-run window: centred, fixed size, no resize, no toolbar.
@MainActor
final class JotSetupWindowController: NSWindowController, NSWindowDelegate {
    let state = JotSetupState()
    private var appearance: JotWindowAppearanceBinding?

    init(services: JotServices, onFinish: @escaping (Bool) -> Void) {
        let size = JotMetric.setupSize
        let window = JotWindowHooks.makeWindow(NSRect(origin: .zero, size: size),
                                                 [.titled, .closable, .fullSizeContentView])
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isOpaque = false
        window.backgroundColor = .clear
        window.title = "Welcome to Jott"
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        super.init(window: window)
        state.onFinish = { [weak self] openAtLogin in
            onFinish(openAtLogin)
            self?.close()
        }
        state.bringToFront = { [weak self] in self?.show() }
        let hosting = NSHostingController(
            rootView: JotSetupView(state: state).environment(services)
                .environment(\.jotBackdropUnderlay, JotWindowHooks.backdropUnderlay).ignoresSafeArea())
        // The window owns its size; don't let the titlebar safe area grow it.
        hosting.sizingOptions = []
        window.contentViewController = hosting
        window.setContentSize(size)
        window.center()
        window.delegate = self
        appearance = JotWindowAppearanceBinding(window: window, settings: services.settings)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        if JotWindowHooks.activatesOnShow { NSApp.activate() }
    }

    func windowWillClose(_ notification: Notification) {
    }
}

/// Preview/QA hooks; the real app leaves these alone.
@MainActor
enum JotWindowHooks {
    static var backdropUnderlay: AnyView?
    /// Lets the preview supply a window subclass (it renders as key for captures).
    static var windowFactory: ((NSRect, NSWindow.StyleMask) -> NSWindow)?
    /// The preview's `--background` turns this off so a capture never takes focus.
    static var activatesOnShow = true

    static func makeWindow(_ rect: NSRect, _ mask: NSWindow.StyleMask) -> NSWindow {
        windowFactory?(rect, mask) ?? NSWindow(contentRect: rect, styleMask: mask, backing: .buffered, defer: false)
    }
}

/// The Appearance setting (toolbar button) on one Jott window. Only the
/// window's own `appearance` is set (its sheets, alerts and menus inherit it), never
/// `NSApp.appearance` (the floating pill is always dark on its own and must
/// not depend on it). A forced Light or Dark keeps
/// Increase Contrast. Applied at once whenever the setting changes.
@MainActor
final class JotWindowAppearanceBinding {
    private weak var window: NSWindow?
    private let settings: any SettingsStoring
    nonisolated(unsafe) private var contrastObserver: NSObjectProtocol?

    init(window: NSWindow, settings: any SettingsStoring) {
        self.window = window
        self.settings = settings
        track()
        contrastObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.apply() }
        }
    }

    deinit {
        if let contrastObserver { NSWorkspace.shared.notificationCenter.removeObserver(contrastObserver) }
    }

    private func track() {
        withObservationTracking { apply() } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.track() } }
        }
    }

    private func apply() {
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let name: NSAppearance.Name? = switch settings.windowAppearance {
        case .system: nil
        case .light: highContrast ? .accessibilityHighContrastAqua : .aqua
        case .dark: highContrast ? .accessibilityHighContrastDarkAqua : .darkAqua
        }
        let appearance = name.flatMap(NSAppearance.init(named:))
        if window?.appearance?.name != appearance?.name { window?.appearance = appearance }
    }
}
