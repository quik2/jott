import AppKit
import SwiftUI

/// Borderless, non-activating panel that can never become key or main, so
/// clicking the pill leaves keyboard focus in the app the user was typing in.
final class FlowPillPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Hosting view that takes the first click without activating Jott, reports
/// right-clicks, and reports the left button's press, drag and release
/// around SwiftUI's own handling (the controller moves the pill with them).
final class FlowPillHostingView<Content: View>: NSHostingView<Content> {
    var onRightMouseDown: ((NSEvent) -> Void)?
    var onMouseDown: (() -> Void)?
    var onMouseDragged: (() -> Void)?
    var onMouseUp: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func rightMouseDown(with event: NSEvent) {
        if let onRightMouseDown { onRightMouseDown(event) } else { super.rightMouseDown(with: event) }
    }
    override func mouseDown(with event: NSEvent) {
        onMouseDown?()
        super.mouseDown(with: event)
    }
    override func mouseDragged(with event: NSEvent) {
        onMouseDragged?()
        super.mouseDragged(with: event)
    }
    override func mouseUp(with event: NSEvent) {
        // SwiftUI first: it must see the drag flag and not take this as a click.
        super.mouseUp(with: event)
        onMouseUp?()
    }
}

/// Owns the pill window: placement on the display under the cursor (400 ms
/// poll) at the user's spot, dragging between spots, click-through everywhere
/// except the pill's hot area and the notice card, and the right-click menu.
@MainActor
final class FlowPillController {
    struct MenuItem {
        var title: String
        var symbol: String
        var action: () -> Void
    }

    let model: FlowPillModel
    private let panel: FlowPillPanel
    private let host: FlowPillHostingView<FlowPillRootView>
    /// A press on the idle pill: where it started, and whether it became a drag.
    private var drag: (pointer: CGPoint, origin: CGPoint, moving: Bool)?
    /// The window is springing to a spot after a drop; placement waits.
    private var settling = false
    private var followTimer: Timer?
    private var hoverTimer: Timer?
    private var snoozeTimer: Timer?
    private var menuOpen = false

    /// Context-menu entries after "Hide for 1 hour"; rebuilt each time the menu opens.
    var menuItems: () -> [MenuItem] = { [] }
    /// Where the pointer is, in screen coordinates. The pill preview's scripted
    /// capture stands in a fixed point here so it can show hover without input.
    var pointerLocation: () -> CGPoint = { NSEvent.mouseLocation }
    /// The spot (`pill_position`), read on every placement so a change in
    /// Settings applies within the 400 ms poll; written when a drag lets go.
    var loadPosition: () -> FlowPillPosition = {
        FlowPillPosition(storageValue: UserDefaults.standard.string(forKey: FlowPillPosition.defaultsKey))
    }
    var savePosition: (FlowPillPosition) -> Void = {
        UserDefaults.standard.set($0.rawValue, forKey: FlowPillPosition.defaultsKey)
    }
    /// `overlay_display_id`: 0 = display under the cursor, -1 = primary, else a CGDirectDisplayID.
    var displayPreference: () -> Int = { UserDefaults.standard.integer(forKey: "overlay_display_id") }

    init(model: FlowPillModel) {
        self.model = model
        let size = FlowPillGeometry.windowSize
        panel = FlowPillPanel(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        panel.title = "Jott Pill"
        // Always dark, never following the system or the app (see FlowPillRootView).
        panel.appearance = NSAppearance(named: .darkAqua)
        host = FlowPillHostingView(rootView: FlowPillRootView(model: model))
        host.frame = CGRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        host.onRightMouseDown = { [weak self] _ in self?.showContextMenu() }
        host.onMouseDown = { [weak self] in self?.pressBegan() }
        host.onMouseDragged = { [weak self] in self?.pressMoved() }
        host.onMouseUp = { [weak self] in self?.pressEnded() }
    }

    func show() {
        reposition(animated: false)
        panel.orderFrontRegardless()
        guard followTimer == nil else { return }
        let follow = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reposition(animated: true) }
        }
        RunLoop.main.add(follow, forMode: .common)
        followTimer = follow
        scheduleHover(every: FlowPillGeometry.hoverFastInterval)
    }

    /// The hit test that toggles click-through and drives hover: ~30 Hz with
    /// the pointer near the pill, 10 Hz elsewhere (`hoverPollInterval`).
    private func scheduleHover(every interval: TimeInterval) {
        guard hoverTimer?.timeInterval != interval else { return }
        hoverTimer?.invalidate()
        let hover = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateHover() }
        }
        hover.tolerance = interval / 10
        RunLoop.main.add(hover, forMode: .common)
        hoverTimer = hover
    }

    // MARK: Placement

    private func targetScreen() -> NSScreen? {
        let preference = displayPreference()
        if preference == -1, let primary = NSScreen.screens.first { return primary }
        if preference > 0, let match = NSScreen.screens.first(where: { Int($0.displayID ?? 0) == preference }) {
            return match
        }
        let mouse = pointerLocation()
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }

    private func reposition(animated: Bool) {
        guard drag?.moving != true, !settling, let screen = targetScreen() else { return }
        let position = loadPosition()
        var animate = animated
        if position != model.position {
            // A new spot from Settings or the menu: the layout flips at once,
            // so the window jumps with it rather than sliding across.
            model.position = position
            host.layoutSubtreeIfNeeded()
            animate = false
        }
        let frame = FlowPillGeometry.windowFrame(workArea: Self.effectiveWorkArea(for: screen), position: position)
        guard frame != panel.frame else { return }
        animate = animate && FlowPillGeometry.shouldAnimateMove(from: panel.frame, to: frame)
        panel.setFrame(frame, display: true, animate: animate)
    }

    // MARK: Dragging

    /// A press on the idle pill may become a drag (it still clicks if it never
    /// moves `dragThreshold`). While dictating, presses only reach the buttons.
    func pressBegan() {
        model.dragMoved = false
        drag = model.pillState.isIdle && !settling ? (pointerLocation(), panel.frame.origin, false) : nil
    }

    func pressMoved() {
        guard var d = drag else { return }
        let p = pointerLocation()
        let dx = p.x - d.pointer.x, dy = p.y - d.pointer.y
        if !d.moving {
            guard hypot(dx, dy) >= FlowPillGeometry.dragThreshold else { return }
            d.moving = true
            model.dragMoved = true
            drag = d
        }
        panel.setFrameOrigin(CGPoint(x: d.origin.x + dx, y: d.origin.y + dy))
    }

    /// Let go: snap to the nearest of the six spots on the display under the
    /// pill and remember it. The layout switches to that spot with the pill
    /// held where it is, then the window springs to the spot.
    func pressEnded() {
        guard let d = drag else { return }
        drag = nil
        guard d.moving else { return }
        let pill = pillRect
        let centre = CGPoint(x: pill.midX, y: pill.midY)
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(centre, $0.frame, false) }) ?? targetScreen()
        else { return }
        let work = Self.effectiveWorkArea(for: screen)
        let position = FlowPillGeometry.nearestPosition(to: centre, workArea: work)
        savePosition(position)
        let keep = FlowPillGeometry.windowFrame(keeping: pill, position: position)
        let target = FlowPillGeometry.windowFrame(workArea: work, position: position)
        model.position = position
        host.layoutSubtreeIfNeeded()
        panel.setFrame(keep, display: true)
        let reduceMotion = model.reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard !reduceMotion, keep != target else {
            panel.setFrame(target, display: true)
            return
        }
        settling = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.32
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            panel.animator().setFrame(target, display: true)
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.settling = false }
        })
    }

    /// The right-click menu's "Reset to bottom centre".
    private func resetPosition() {
        savePosition(.bottomCenter)
        reposition(animated: false)
    }

    /// `visibleFrame` keeps the Dock's strip reserved even while the Dock is hidden by a
    /// full-screen Space, which would leave the pill floating in the middle of the window.
    /// When the Dock is not actually on this screen, the pill uses the screen's real bottom.
    static func effectiveWorkArea(for screen: NSScreen) -> CGRect {
        var area = screen.visibleFrame
        let reserved = area.minY - screen.frame.minY
        guard reserved > 0, !isDockOnScreen(screen) else { return area }
        area.origin.y = screen.frame.minY
        area.size.height += reserved
        return area
    }

    /// The Dock's own windows at the Dock window level, on screen or not, and
    /// when they were looked up. Listing every window on every display on each
    /// 400 ms placement was most of what an idle Jott did; the Dock's few windows
    /// are found every 10 s and in between asked about by number.
    private static var dockWindows: (ids: [CGWindowID], foundAt: Date) = ([], .distantPast)

    private static func dockWindowDescriptions() -> [[String: Any]]? {
        let dockLevel = Int(CGWindowLevelForKey(.dockWindow))
        if dockWindows.ids.isEmpty || Date().timeIntervalSince(dockWindows.foundAt) > 10 {
            guard let all = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else { return nil }
            let ids = all.compactMap { window -> CGWindowID? in
                guard window[kCGWindowOwnerName as String] as? String == "Dock",
                      window[kCGWindowLayer as String] as? Int == dockLevel else { return nil }
                return (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value
            }
            dockWindows = (ids, Date())
        }
        let ids = dockWindows.ids
        guard !ids.isEmpty else { return [] }
        var pointers = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        guard let array = CFArrayCreate(nil, &pointers, pointers.count, nil),
              let windows = CGWindowListCreateDescriptionFromArray(array) as? [[String: Any]] else { return nil }
        // A window went away (the Dock restarted): look them all up again next time.
        if windows.count != ids.count { dockWindows.ids = [] }
        return windows
    }

    /// The Dock bar is showing exactly while the Dock's own window at the Dock window level
    /// is on screen; in a full-screen Space that window is off screen until the Dock is revealed.
    private static func isDockOnScreen(_ screen: NSScreen) -> Bool {
        guard let windows = dockWindowDescriptions() else { return true }
        // Core Graphics window bounds are top-left-origin, measured from the primary display.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        for window in windows {
            guard window[kCGWindowIsOnscreen as String] as? Bool == true,
                  let boundsDict = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else { continue }
            let appKitBounds = CGRect(x: bounds.minX, y: primaryHeight - bounds.maxY,
                                      width: bounds.width, height: bounds.height)
            if appKitBounds.intersects(screen.frame) { return true }
        }
        return false
    }

    // MARK: Hit testing

    private var pillRect: CGRect {
        FlowPillGeometry.pillRect(size: model.pillState.size, window: panel.frame, position: model.position)
    }

    /// The notice card in screen coordinates (the view reports it top-left-origin in window space).
    private var noticeScreenRect: CGRect? {
        guard model.notice != nil, let r = model.noticeRect, r.width > 0 else { return nil }
        let f = panel.frame
        return CGRect(x: f.minX + r.minX, y: f.maxY - r.maxY, width: r.width, height: r.height)
    }

    /// The notice card's action or close button under `point`, if a card is up.
    private func noticeButton(at point: CGPoint) -> FlowPillNoticePart? {
        guard model.notice != nil else { return nil }
        let f = panel.frame
        for part in [FlowPillNoticePart.action, .close] {
            guard let r = model.noticeParts[part] else { continue }
            let screen = CGRect(x: f.minX + r.minX, y: f.maxY - r.maxY, width: r.width, height: r.height)
            if screen.contains(point) { return part }
        }
        return nil
    }

    private func updateHover() {
        guard panel.isVisible, !model.isInvisible else {
            if !panel.ignoresMouseEvents { panel.ignoresMouseEvents = true }
            model.setHovering(false)
            model.setHoveredButton(nil)
            model.setHoveredNoticePart(nil)
            scheduleHover(every: FlowPillGeometry.hoverSlowInterval)
            return
        }
        if menuOpen || drag?.moving == true {
            if panel.ignoresMouseEvents { panel.ignoresMouseEvents = false }
            scheduleHover(every: FlowPillGeometry.hoverFastInterval)
            return
        }
        let mouse = pointerLocation()
        let state = model.pillState
        let hot = FlowPillGeometry.hotRect(size: state.size, window: panel.frame,
                                           extended: state.isIdle, position: model.position)
        let card = noticeScreenRect
        scheduleHover(every: FlowPillGeometry.hoverPollInterval(pointer: mouse, hot: hot, card: card))
        let overCard = card?.insetBy(dx: -4, dy: -4).contains(mouse) ?? false
        let inside = hot.contains(mouse) || overCard
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
        model.setHovering(hot.contains(mouse))
        // The hands-free buttons' tooltips, from the same poll.
        model.setHoveredButton(state == .handsFree
            ? FlowPillGeometry.handsFreeButton(at: mouse, window: panel.frame, position: model.position) : nil)
        // And the notice card's buttons, from the frames the card reports.
        model.setHoveredNoticePart(noticeButton(at: mouse))
    }

    #if JOT_ACCEPTANCE
    /// The pill window's frame and the clickable parts inside it, all in
    /// AppKit screen coordinates, for the acceptance runner.
    var acceptanceGeometry: [String: Any] {
        func rect(_ r: CGRect) -> [String: Double] {
            ["x": Double(r.minX), "y": Double(r.minY), "w": Double(r.width), "h": Double(r.height)]
        }
        let f = panel.frame
        func fromRoot(_ r: CGRect) -> CGRect {
            CGRect(x: f.minX + r.minX, y: f.maxY - r.maxY, width: r.width, height: r.height)
        }
        var reply: [String: Any] = [
            "panel": rect(f),
            "pill": rect(pillRect),
            "state": "\(model.pillState)",
            "ignoresMouse": panel.ignoresMouseEvents,
        ]
        let handsFree = FlowPillGeometry.pillRect(size: FlowPillState.handsFree.size, window: f, position: model.position)
        reply["cancelCenter"] = ["x": Double(FlowPillGeometry.buttonCenter(.cancel, pill: handsFree).x),
                                 "y": Double(FlowPillGeometry.buttonCenter(.cancel, pill: handsFree).y)]
        reply["stopCenter"] = ["x": Double(FlowPillGeometry.buttonCenter(.stop, pill: handsFree).x),
                               "y": Double(FlowPillGeometry.buttonCenter(.stop, pill: handsFree).y)]
        if let card = noticeScreenRect { reply["notice"] = rect(card) }
        if let r = model.noticeParts[.action] { reply["noticeAction"] = rect(fromRoot(r)) }
        if let r = model.noticeParts[.close] { reply["noticeClose"] = rect(fromRoot(r)) }
        return reply
    }
    #endif

    // MARK: Hide for 1 hour

    func snooze(for seconds: TimeInterval) {
        model.snoozed = true
        model.setHovering(false)
        snoozeTimer?.invalidate()
        let timer = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.snoozed = false }
        }
        RunLoop.main.add(timer, forMode: .common)
        snoozeTimer = timer
    }

    // MARK: Context menu

    private func showContextMenu() {
        guard !model.isInvisible else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(FlowPillMenuItem("Hide for 1 hour", symbol: "alarm") { [weak self] in
            self?.snooze(for: 3600)
        })
        for item in menuItems() {
            menu.addItem(FlowPillMenuItem(item.title, symbol: item.symbol, handler: item.action))
        }
        let reset = FlowPillMenuItem("Reset to bottom centre", symbol: "arrow.down.to.line") { [weak self] in
            self?.resetPosition()
        }
        reset.isEnabled = model.position != .bottomCenter
        menu.addItem(reset)

        let visible = (panel.screen ?? targetScreen())?.visibleFrame ?? panel.frame
        let origin = FlowPillGeometry.contextMenuOrigin(pill: pillRect, menuSize: menu.size, visible: visible,
                                                        below: model.position.isTop)
        menuOpen = true
        model.setHovering(true)
        // A nil view puts the menu in screen coordinates; this blocks while the menu tracks.
        menu.popUp(positioning: nil, at: origin, in: nil)
        menuOpen = false
        updateHover()
    }
}

/// An NSMenuItem that runs a closure.
final class FlowPillMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, symbol: String? = nil, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func fire() { handler() }
}

extension NSScreen {
    /// CoreGraphics display identifier, as stored in `overlay_display_id`.
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}
