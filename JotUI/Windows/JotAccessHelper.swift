import AppKit
import SwiftUI

// The Full Disk Access helper for "Your texting style": a small floating
// panel shown next to System Settings with Jott's own icon to drag into the
// Full Disk Access list. macOS never adds an app to that list by itself, and
// dragging the app in replaces "+", a file picker and finding Jott in it.
//
// It only ever offers Jott's own bundle URL. It does not look at System
// Settings or any other app's windows, so it cannot know where System
// Settings is; it sits at the bottom centre of the screen Jott is on, and
// the user can move it.

/// The panel. One for the app; `show` reuses it.
@MainActor
final class JotAccessHelperPanel {
    static let shared = JotAccessHelperPanel()

    private var panel: NSPanel?
    private var onClose: (() -> Void)?

    var isVisible: Bool { panel?.isVisible ?? false }
    /// For the preview's captures.
    var window: NSWindow? { panel }

    /// Shows the panel above other apps' windows without making Jott active.
    /// `onClose` runs when the user closes it, not when `close()` is called.
    func show(onClose: @escaping () -> Void) {
        self.onClose = onClose
        let panel = self.panel ?? make()
        self.panel = panel
        if !panel.isVisible {
            place(panel)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = JotMotionOverride.reduceMotion ? 0.12 : 0.22
                panel.animator().alphaValue = 1
            }
        } else {
            panel.orderFrontRegardless()
        }
    }

    /// Hides the panel (access works, or the walk-through ended).
    func close() {
        onClose = nil
        panel?.orderOut(nil)
    }

    private func userClosed() {
        let onClose = self.onClose
        close()
        onClose?()
    }

    private func make() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: JotMetric.accessHelperWidth, height: 100),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Jott"
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let content = JotAccessHelperView { [weak self] in self?.userClosed() }.modifier(JotReduceMotionRoot())
        let hosting = JotFirstMouseHostingView(rootView: AnyView(content))
        panel.contentView = hosting
        panel.setContentSize(hosting.fittingSize)
        return panel
    }

    /// Bottom centre of the screen Jott is on, clear of the Dock. System
    /// Settings opens above that on most screens.
    private func place(_ panel: NSPanel) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2,
                                     y: visible.minY + JotMetric.cardPaddingH * 2))
    }
}

/// The panel's content: Jott's icon to drag, one instruction, a close button.
struct JotAccessHelperView: View {
    let onClose: () -> Void

    @State private var hovered = false
    @Environment(\.jotReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            JotDraggableApp(url: Bundle.main.bundleURL)
                .frame(width: JotMetric.accessHelperIcon, height: JotMetric.accessHelperIcon)
                .scaleEffect(hovered && !reduceMotion ? 1.05 : 1)
                .animation(JotMotion.hover, value: hovered)
                .onHover { hovered = $0 }
                .help("Drag Jott into the Full Disk Access list")
            VStack(alignment: .leading, spacing: 4) {
                Text("Drag Jott into the list")
                    .font(JotFont.make(.body, .semibold))
                    .foregroundStyle(JotColor.primary)
                Text("Then switch it on. Jott takes it from there.")
                    .font(JotFont.make(.secondary))
                    .foregroundStyle(JotColor.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, JotMetric.cardPaddingV)
        .padding(.trailing, JotMetric.cardPaddingH)
        .padding(.vertical, JotMetric.cardPaddingV)
        .frame(width: JotMetric.accessHelperWidth, alignment: .leading)
        .overlay(alignment: .topTrailing) {
            JotCloseButton(action: onClose)
                .padding(JotMetric.hitSlop * 2)
        }
        .jotGlass(lifted: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Add Jott to Full Disk Access")
    }
}

/// Jott's app icon as a drag source: it puts Jott's own bundle URL on the
/// drag pasteboard as a file URL, exactly what dragging the app from the
/// Finder does, so the Full Disk Access list accepts it.
struct JotDraggableApp: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> JotAppDragView { JotAppDragView(url: url) }
    func updateNSView(_ view: JotAppDragView, context: Context) {}
}

final class JotAppDragView: NSView, NSDraggingSource {
    private let url: URL
    private let icon: NSImage
    private var dragging = false { didSet { needsDisplay = true } }

    init(url: URL) {
        self.url = url
        icon = NSWorkspace.shared.icon(forFile: url.path)
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Jott. Drag it into the Full Disk Access list.")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        icon.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: dragging ? 0.4 : 1)
    }

    /// The panel never becomes key, so the first click must start the drag.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {
        guard !dragging else { return }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(bounds, contents: icon)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    /// Copy or link only: never move, so a drop on a Finder window can't move
    /// Jott out of Applications.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .link] : []
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        dragging = true
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragging = false
    }
}

/// A hosting view whose buttons work on the first click in a panel that
/// never becomes key.
final class JotFirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
