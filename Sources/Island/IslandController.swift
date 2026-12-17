import AppKit
import Combine
import SwiftUI

/// The island's one window: a borderless non-activating panel that can
/// become key only while the island is open, so typing in it never makes
/// Jott the active app (the app behind keeps its menu bar and gets its
/// focus back when the island folds). Keys go to the island's model before
/// any field.
final class IslandPanel: NSPanel {
    var allowsKey = false
    var onKeyDown: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, let onKeyDown, onKeyDown(event) { return }
        super.sendEvent(event)
    }
}

/// Takes the first click without activating Jott and reports presses,
/// drags, releases, right-clicks and the pointer entering or leaving (an
/// `.activeAlways` tracking area: no polling). SwiftUI sees every event
/// first, so buttons inside a peek or the hands-free pill still work.
final class IslandHostingView: NSHostingView<IslandRootView> {
    var onMouseDown: ((NSEvent) -> Void)?
    var onMouseDragged: ((NSEvent) -> Void)?
    var onMouseUp: ((NSEvent) -> Void)?
    var onRightMouseDown: ((NSEvent) -> Bool)?
    var onHover: ((Bool) -> Void)?
    /// The pointer moved over the open island (its rim's light follows).
    var onMove: ((NSEvent) -> Void)?
    private var area: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(a)
        area = a
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHover?(false)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        onMove?(event)
    }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?(event)
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        onMouseDragged?(event)
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        onMouseUp?(event)
    }

    override func rightMouseDown(with event: NSEvent) {
        if onRightMouseDown?(event) == true { return }
        super.rightMouseDown(with: event)
    }
}

/// Owns the island's window: where it sits (one of the six pill spots, on
/// the screen of the focused window), how big the window is (it hugs the
/// visible shape; it grows before a shape grows and shrinks after the spring
/// settles, never animating), hover, clicks and drags on the pill, opening
/// and folding, keys, and what the app behind had in focus when it opened.
/// Nothing here runs on a timer at rest: placement follows notifications.
@MainActor
final class IslandController: NSObject, NSWindowDelegate {
    let model: IslandModel
    private let panel: IslandPanel
    private let host: IslandHostingView

    /// Hides the pill for an hour (the right-click menu).
    var onSnooze: () -> Void = {}
    /// The island folded (any way).
    var onClosed: () -> Void = {}
    /// Another app came to the front (a peek leaves).
    var onAppSwitch: () -> Void = {}
    /// The island opened (a peek it grew from has done its job).
    var onOpened: () -> Void = {}
    /// Whether a dictation is being processed (a click then only squishes,
    /// and the open waits until it is delivered).
    var isProcessing: () -> Bool = { false }
    /// The app behind when the island opened (the paste target).
    private(set) var targetApp: NSRunningApplication?

    var loadPosition: () -> FlowPillPosition = {
        FlowPillPosition(storageValue: UserDefaults.standard.string(forKey: FlowPillPosition.defaultsKey))
    }
    /// The usable part of a screen (the Dock and menu bar left out). A check
    /// passes its own to put the real window off screen.
    var workArea: (NSScreen) -> CGRect = { FlowPillController.effectiveWorkArea(for: $0) }
    var savePosition: (FlowPillPosition) -> Void = {
        UserDefaults.standard.set($0.rawValue, forKey: FlowPillPosition.defaultsKey)
    }

    /// Where the pill's base is, in screen coordinates (the work area's
    /// bottom or top edge at the spot's column).
    private var anchor = CGPoint.zero
    private var screen: NSScreen?
    private var position: FlowPillPosition = .bottomCenter

    private var press: (start: CGPoint, origin: CGPoint, moving: Bool)?
    private var dragging = false
    private var openedAt = Date.distantPast
    private var pendingOpen = false
    private var hoverWork: DispatchWorkItem?
    private var hintWork: DispatchWorkItem?
    private var shrinkWork: DispatchWorkItem?
    private var outsideMonitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var cancellables: [AnyCancellable] = []
    private var refitQueued = false
    private var menuOpen = false
    /// While open, Jott is something the user is working in: macOS must not
    /// nap it (typing, the line's read and its timers run at full speed).
    private var openActivity: NSObjectProtocol?

    static let hintCountKey = "island_hint_count"
    static let hoverDwell: TimeInterval = 0.08
    static let hoverGrace: TimeInterval = 0.06
    static let hintDelay: TimeInterval = 1.2
    /// The pill's hover target, once the pointer has dwelt on it.

    init(model: IslandModel) {
        self.model = model
        panel = IslandPanel(contentRect: CGRect(x: 0, y: 0, width: 88, height: 28),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        host = IslandHostingView(rootView: IslandRootView(model: model))
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Just below the Dock in every state: a revealed Dock covers the
        // pill, the island's own menus and tooltips draw above it.
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        // Never in screen shares or recordings, except with the debug default
        // `island_capturable` (live testing, the demo video).
        panel.sharingType = UserDefaults.standard.bool(forKey: "island_capturable") ? .readOnly : .none
        panel.allowsToolTipsWhenApplicationIsInactive = true
        panel.title = "Jott"
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.delegate = self
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        panel.setAccessibilityLabel("Jott")

        panel.onKeyDown = { [weak self] event in self?.keyDown(event) ?? false }
        host.onMouseDown = { [weak self] e in self?.mouseDown(e) }
        host.onMouseDragged = { [weak self] e in self?.mouseDragged(e) }
        host.onMouseUp = { [weak self] e in self?.mouseUp(e) }
        host.onRightMouseDown = { [weak self] e in self?.rightMouseDown(e) ?? false }
        host.onHover = { [weak self] inside in self?.pointer(inside: inside) }
        host.onMove = { [weak self] e in
            guard let self, self.model.isOpen else { return }
            // SwiftUI's space: top-left origin.
            let p = CGPoint(x: e.locationInWindow.x, y: self.panel.frame.height - e.locationInWindow.y)
            self.model.pointer = p
        }
        model.actions.kindOf = { AppKindTable.kind(forBundleIdentifier: $0) }

        model.actions.close = { [weak self] in self?.close() }
        // Any change to what the island shows may need a bigger or smaller
        // window: fitted on the next turn, after SwiftUI has the new values.
        trackShape()
        observe()
    }

    func show() {
        place()
        panel.orderFrontRegardless()
    }

    // MARK: Placement (notifications only)

    private func observe() {
        let center = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        observers = [
            center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close(instant: true); self?.place() }
            },
            workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close(instant: true); self?.place() }
            },
            workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    if app?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                        self.close()
                        self.onAppSwitch()
                    }
                    self.place()
                }
            },
            workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close(instant: true) }
            },
            workspace.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close(instant: true) }
            },
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close(instant: true) }
            },
            // The Dock moved, appeared or started hiding.
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.dock.prefchanged"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.place() }
            },
        ]
        // The spot (Settings, or a drag).
        UserDefaults.standard.publisher(for: \.pill_position).dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.place() } }
        }.store(in: &cancellables)
    }

    /// The screen of the focused window: the frontmost app's frontmost
    /// on-screen window (looked up only when apps change), else the main
    /// screen. Never follows the pointer.
    private func focusedScreen() -> NSScreen? {
        guard NSScreen.screens.count > 1, let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return NSScreen.main ?? NSScreen.screens.first }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        for window in list {
            guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == app.processIdentifier,
                  window[kCGWindowLayer as String] as? Int == 0,
                  let dict = window[kCGWindowBounds as String] as? NSDictionary,
                  let b = CGRect(dictionaryRepresentation: dict) else { continue }
            let center = CGPoint(x: b.midX, y: primaryHeight - b.midY)
            if let s = NSScreen.screens.first(where: { $0.frame.contains(center) }) { return s }
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    /// Puts the pill at its spot on the focused window's screen. Never while
    /// open or dragging (the island never moves under the pointer).
    /// Writes a model value only when it changes: an @Observable setter
    /// notifies (and SwiftUI re-renders) even for the same value.
    private func update<T: Equatable>(_ key: ReferenceWritableKeyPath<IslandModel, T>, _ value: T) {
        if model[keyPath: key] != value { model[keyPath: key] = value }
    }

    func place() {
        guard !model.isOpen, !dragging, let screen = focusedScreen() else { return }
        self.screen = screen
        position = loadPosition()
        let work = workArea(screen)
        let inset = IslandMetric.inset
        let column = FlowPillGeometry.columnWidth / 2
        let x: CGFloat = switch position.column {
        case .leading: work.minX + inset + column
        case .center: work.midX.rounded()
        case .trailing: work.maxX - inset - column
        }
        anchor = CGPoint(x: x, y: position.isTop ? work.maxY : work.minY)
        withoutAnimation {
            update(\.growsDown, position.isTop)
            // The card may be at most the visible height minus margins.
            update(\.maxHeight, min(IslandMetric.maxHeight, work.height - IslandMetric.inset - 24))
            // Near a screen edge the open island slides into the screen; the capsule stays.
            let half = IslandMetric.width / 2
            let left = work.minX + 12, right = work.maxX - 12
            update(\.offsetX, max(left - (x - half), 0) + min(right - (x + half), 0))
        }
        refit(exact: true)
    }

    // MARK: Window fitting

    /// What must be inside the window right now, in "anchor space": x from
    /// the pill's centre, y away from the screen edge it sits on.
    private func requiredExtent() -> CGRect {
        if model.isOpen {
            // As tall as the island can ever be, from the moment it opens: it
            // changes height as you type or open a panel, and resizing the
            // window for each change re-laid out the whole island every
            // keystroke. One resize at open, none while open; a click in the
            // empty room above a short island closes it, like any click outside.
            return openRoom
        }
        return IslandGeometry.closedExtent(shape: model.shapeSize, pillInset: IslandMetric.inset)
    }

    private var openRoom: CGRect {
        let m = IslandMetric.shadowMargin
        let w = IslandMetric.width, h = model.maxHeight
        return CGRect(x: model.offsetX - w / 2 - m, y: IslandMetric.inset - m, width: w + 2 * m, height: h + 2 * m)
    }

    private func frame(for extent: CGRect) -> CGRect {
        let y = position.isTop ? anchor.y - extent.maxY : anchor.y + extent.minY
        return CGRect(x: anchor.x + extent.minX, y: y, width: extent.width, height: extent.height)
    }

    private func extent(of frame: CGRect) -> CGRect {
        let minY = position.isTop ? anchor.y - frame.maxY : frame.minY - anchor.y
        return CGRect(x: frame.minX - anchor.x, y: minY, width: frame.width, height: frame.height)
    }

    /// Refits whenever anything the window's size depends on changes
    /// (Observation tracks exactly what `requiredExtent` reads).
    private func trackShape() {
        withObservationTracking { _ = requiredExtent() } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.queueRefit()
                    self?.trackShape()
                }
            }
        }
    }

    private func queueRefit() {
        guard !refitQueued else { return }
        refitQueued = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.refitQueued = false
                self?.refit(exact: false)
            }
        }
    }

    /// Grows the window at once when the shape needs more room; shrinks it
    /// only after the spring has settled. The content stays on the same
    /// screen pixels: the root view is told where the pill is in the window
    /// in the same turn the frame changes.
    private func refit(exact: Bool) {
        guard !dragging else { return }
        let need = requiredExtent()
        let have = extent(of: panel.frame)
        let target: CGRect
        if exact || panel.frame.width < 2 {
            target = need
        } else if have.contains(need) {
            if have != need { scheduleShrink() }
            return
        } else {
            target = have.union(need)
            scheduleShrink()
        }
        apply(extent: target)
    }

    private func apply(extent e: CGRect) {
        let f = frame(for: e)
        withoutAnimation {
            update(\.windowSize, f.size)
            update(\.anchorX, -e.minX)
            update(\.bottomPad, -e.minY + IslandMetric.inset)
        }
        host.layoutSubtreeIfNeeded()
        if f != panel.frame { panel.setFrame(f, display: true) }
    }

    private func scheduleShrink() {
        shrinkWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.shrinkWork = nil
                let need = self.requiredExtent()
                if need != self.extent(of: self.panel.frame) { self.apply(extent: need) }
            }
        }
        shrinkWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + IslandMotion.settle + 0.1,
                                      execute: work)
    }

    private func withoutAnimation(_ body: () -> Void) {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t, body)
    }

    // MARK: Hover

    private func pointer(inside: Bool) {
        guard !model.isOpen, !dragging, !menuOpen else { return }
        hoverWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.setHovering(inside) }
        }
        hoverWork = work
        // Fly-bys under 120 ms do nothing; leaving waits a 180 ms grace.
        DispatchQueue.main.asyncAfter(deadline: .now() + (inside ? Self.hoverDwell : Self.hoverGrace), execute: work)
    }

    private func setHovering(_ on: Bool) {
        guard model.hovering != on else { return }
        update(\.hovering, on)
        hintWork?.cancel()
        if !on {
            update(\.showsHint, false)
            return
        }
        guard UserDefaults.standard.integer(forKey: Self.hintCountKey) < 3 else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.model.hovering, !self.model.isOpen else { return }
                self.model.showsHint = true
            }
        }
        hintWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hintDelay, execute: work)
    }

    // MARK: Clicks and drags on the pill

    /// A click opens the island from the pill at rest, its hover lift, a
    /// processing pill (queued) and peeks that carry no button.
    private var clickOpens: Bool {
        if let peek = model.peek {
            switch peek {
            case .copied, .secureField, .cantHear: return true
            case .notCaught(let retry): return !retry
            case .micLost, .notice: return false
            }
        }
        switch model.pill {
        case .rest, .warmingUp, .unavailable, .hidden, .processing, .error: return true
        case .listening: return false
        }
    }

    private func mouseDown(_ event: NSEvent) {
        if model.isOpen {
            // The shadow halo around the card counts as outside.
            if !cardRect.contains(event.locationInWindow) { close() }
            return
        }
        guard clickOpens else { return }
        update(\.pressed, true)
        press = (NSEvent.mouseLocation, panel.frame.origin, false)
    }

    private func mouseDragged(_ event: NSEvent) {
        guard var p = press, model.pill == .rest || model.pill == .hidden, model.peek == nil else { return }
        let now = NSEvent.mouseLocation
        let dx = now.x - p.start.x, dy = now.y - p.start.y
        if !p.moving {
            guard hypot(dx, dy) >= FlowPillGeometry.dragThreshold else { return }
            p.moving = true
            dragging = true
            update(\.pressed, false)
            update(\.hovering, false)
            press = p
        }
        panel.setFrameOrigin(CGPoint(x: p.origin.x + dx, y: p.origin.y + dy))
    }

    private func mouseUp(_ event: NSEvent) {
        guard let p = press else { return }
        press = nil
        update(\.pressed, false)
        if p.moving {
            drop()
            return
        }
        guard Date().timeIntervalSince(openedAt) > 0.35 else { return }
        if isProcessing() {
            // Never opens mid-processing (it would take the paste target);
            // opens the moment the text is delivered.
            pendingOpen = true
            return
        }
        open()
    }

    /// Let go after a drag: the nearest of the six spots on the screen
    /// under the pill, remembered; the window settles there.
    private func drop() {
        dragging = false
        let f = panel.frame
        let base = CGPoint(x: f.midX, y: position.isTop ? f.maxY : f.minY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: base.x, y: f.midY)) }) ?? self.screen
        else { return place() }
        let work = FlowPillController.effectiveWorkArea(for: screen)
        let spot = FlowPillGeometry.nearestPosition(to: CGPoint(x: f.midX, y: f.midY), workArea: work)
        savePosition(spot)
        place()
    }

    private func rightMouseDown(_ event: NSEvent) -> Bool {
        guard !model.isOpen else { return false }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(FlowPillMenuItem("Hide for 1 hour", symbol: "alarm") { [weak self] in self?.onSnooze() })
        menu.addItem(FlowPillMenuItem("Quit Jott", symbol: "power") { NSApp.terminate(nil) })
        menuOpen = true
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        menuOpen = false
        return true
    }

    /// Delivery finished: a click that waited for it opens now.
    func processingEnded() {
        guard pendingOpen else { return }
        pendingOpen = false
        open()
    }

    // MARK: Open and fold

    var isOpen: Bool { model.isOpen }

    func toggle() {
        if model.isOpen { close() } else { open() }
    }

    /// Opens without activating Jott: the app in front stays in front. No
    /// field takes the cursor (fn still dictates into that app).
    func open(_ view: IslandView? = nil) {
        guard !model.isOpen else {
            if let view { model.show(view) }
            return
        }
        hoverWork?.cancel()
        hintWork?.cancel()
        openedAt = Date()
        onOpened()
        let count = UserDefaults.standard.integer(forKey: Self.hintCountKey)
        if count < 3 { UserDefaults.standard.set(count + 1, forKey: Self.hintCountKey) }
        place()
        captureTarget()
        // Room for the tallest island first, then the spring starts next
        // turn, so the growing shape is never clipped.
        apply(extent: extent(of: panel.frame).union(openRoom))
        panel.allowsKey = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.makeKey()
        installOutsideMonitor()
        if openActivity == nil {
            openActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated], reason: "The island is open")
        }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.panel.isKeyWindow || self.panel.allowsKey else { return }
                self.model.open(view)
                self.scheduleShrink()
                NSAccessibility.post(element: self.panel, notification: .focusedWindowChanged)
            }
        }
    }

    /// Folds back into the pill. `instant` for a Space switch, a lock or
    /// sleep (nothing is left drawn).
    func close(instant: Bool = false) {
        guard model.isOpen || panel.allowsKey else { return }
        removeOutsideMonitor()
        if let openActivity { ProcessInfo.processInfo.endActivity(openActivity) }
        openActivity = nil
        if instant {
            withoutAnimation { model.close() }
        } else {
            model.close()
        }
        panel.allowsKey = false
        panel.becomesKeyOnlyIfNeeded = true
        if panel.isKeyWindow {
            panel.resignKey()
            // Key goes back to the app that was in front (it never stopped
            // being the active app).
            NSApp.deactivate()
        }
        if instant { refit(exact: true) } else { scheduleShrink() }
        onClosed()
    }

    func windowDidResignKey(_ notification: Notification) {
        guard model.isOpen, !menuOpen else { return }
        close()
    }

    private func installOutsideMonitor() {
        removeOutsideMonitor()
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.close() } }
        }
    }

    private func removeOutsideMonitor() {
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        outsideMonitor = nil
    }

    /// The open island and its chips, in window coordinates (bottom-left origin).
    private var cardRect: CGRect {
        let chips = model.showsChips ? IslandMetric.chipLift + IslandMetric.chipHeight : 0
        let h = max(model.openHeight, chips), w = IslandMetric.width
        let x = model.anchorX + model.offsetX - w / 2
        let y = position.isTop ? panel.frame.height - model.bottomPad - h : model.bottomPad
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// The app in front, and whether its focused element takes text: then
    /// Return pastes there; otherwise it copies.
    private func captureTarget() {
        let own = ProcessInfo.processInfo.processIdentifier
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != own else {
            targetApp = nil
            model.pasteTarget = nil
            return
        }
        targetApp = app
        model.pasteTarget = IslandPasteTarget(appName: app.localizedName, bundleID: app.bundleIdentifier, canPaste: false)
        ScreenContextReader.shared.focusedFieldKind(pid: app.processIdentifier, bundleIdentifier: app.bundleIdentifier) {
            [weak self] kind in
            MainActor.assumeIsolated {
                guard let self, self.targetApp == app else { return }
                self.model.pasteTarget?.canPaste = kind == .text || kind == .unknown
            }
        }
    }

    // MARK: Keys

    private func keyDown(_ event: NSEvent) -> Bool {
        guard model.isOpen, let key = Self.key(for: event) else { return false }
        return model.handle(key)
    }

    static func key(for event: NSEvent) -> IslandKey? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let command = flags.contains(.command)
        switch event.keyCode {
        case 53: return .escape
        case 126: return .up
        case 125: return .down
        case 123 where !command: return .left
        case 124 where !command: return .right
        case 48: return .tab
        case 36, 76: return .enter(command: command)
        case 51 where command: return .deleteRow
        default: break
        }
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if command {
            switch chars {
            case "c": return .copy
            case "w": return .closeWindow
            case "z": return flags.contains(.shift) ? nil : .undo
            default: return nil
            }
        }
        guard !flags.contains(.control), let typed = event.characters, let scalar = typed.unicodeScalars.first,
              !(0xF700...0xF8FF).contains(scalar.value), scalar.properties.generalCategory != .control else { return nil }
        return .character(typed)
    }
}
