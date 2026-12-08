import Foundation
import SwiftUI

/// A glass card that grows out of the pill (errors, update available).
struct FlowPillNotice: Identifiable, Equatable {
    enum Status: Equatable { case info, error }

    /// One accent action button.
    struct Action: Equatable {
        var title: String
        var handler: @MainActor () -> Void

        static func == (a: Action, b: Action) -> Bool { a.title == b.title }
    }

    var id = UUID()
    var status: Status
    var title: String
    var action: Action?
}

/// Tooltip text; `{key}` is drawn as a key chip showing `keyLabel`.
struct FlowPillTooltip: Equatable {
    var text: String
    var keyLabel: String?
}

/// The tooltip-style hint shown after a tap of the hold key (not an error).
enum FlowPillHint {
    static let holdKey = "Hold {key} and think out loud, then let go."
    static let duration: TimeInterval = 3
}


/// Observable state behind the pill views. Holds no reference to AppState so
/// the views can be rendered offscreen (`make pill-snapshots`) and driven by
/// the preview app.
@MainActor
final class FlowPillModel: ObservableObject {
    enum Phase: Equatable { case idle, recording, processing, success }

    @Published var phase: Phase = .idle
    @Published var triggerMode: RecordingTriggerModeLite = .hold
    /// False until the first real audio arrives: beads stay faint (initializing).
    @Published var micActive = false
    @Published var showingError = false
    @Published var hovering = false
    /// Displayed voice level, 0...1, eased per frame toward the live target.
    @Published var level: Double = 0
    @Published var tooltip: FlowPillTooltip?
    /// A hint that stays for its own few seconds whatever the pointer does;
    /// drawn like a tooltip, in its place.
    @Published var hint: FlowPillTooltip?
    @Published var notice: FlowPillNotice?
    /// The hands-free button under the pointer (from the controller's poll).
    @Published private(set) var hoveredButton: FlowPillButton?
    /// The notice card's button under the pointer (from the controller's poll).
    @Published private(set) var hoveredNoticePart: FlowPillNoticePart?
    /// The idle bar is shown only after setup and while not snoozed. Dictation,
    /// errors and notices always show.
    @Published var idleBarEnabled = true
    @Published var snoozed = false
    /// Speech engine readiness; `.ready` unless the app says otherwise.
    @Published var engineStatus: FlowPillEngineStatus = .ready {
        didSet {
            if engineStatus == .loading, oldValue != .loading { loadingSince = Date() }
        }
    }
    /// When loading began (drives the slow fill).
    private(set) var loadingSince = Date()

    /// Labels for the key chip, from the app's configured shortcuts (nil = disabled).
    @Published var holdKeyLabel: String?
    @Published var toggleKeyLabel: String?

    /// Which of the six spots the pill lives in (the controller places the
    /// window; the views lay out toward the screen's middle from there).
    @Published var position: FlowPillPosition = .bottomCenter
    /// The current press moved far enough to be a drag: its release is not a click.
    var dragMoved = false

    /// Fixed animation time for deterministic renders; nil = live clock.
    var fixedTime: Double?
    /// Forces Reduce Motion / Reduce Transparency on or off (preview and
    /// snapshots); nil follows the system setting.
    @Published var reduceMotionOverride: Bool?
    @Published var reduceTransparencyOverride: Bool?

    var onPillClick: () -> Void = {}
    var onCancel: () -> Void = {}
    var onStop: () -> Void = {}
    /// The notice's close button was pressed (before the card goes).
    var onNoticeClosed: (FlowPillNotice) -> Void = { _ in }

    /// The notice card's frame in the root view (top-left origin); the
    /// controller adds it to the clickable area.
    var noticeRect: CGRect? { noticeParts[.card] }
    /// The card and its action and close buttons, in that same space
    /// (reported by the views while a card is up).
    var noticeParts: [FlowPillNoticePart: CGRect] = [:]

    private var smoother = FlowPillLevelSmoother()
    private var targetLevel: Double = 0
    private var frameTimer: Timer?
    private var tooltipTask: Task<Void, Never>?

    var isInvisible: Bool {
        (!idleBarEnabled || snoozed) && phase == .idle && !showingError && notice == nil
    }

    var pillState: FlowPillState {
        if isInvisible { return .hidden }
        if showingError { return .error }
        switch phase {
        case .idle:
            switch engineStatus {
            case .loading: return .warmingUp
            case .failed: return .unavailable
            case .ready: return hovering ? .ready : .resting
            }
        case .recording:
            if !micActive { return .initializing }
            return triggerMode == .toggle ? .handsFree : .listening
        case .processing: return .processing
        case .success: return .success
        }
    }

    /// Clicking the pill only starts dictation from the ready state.
    func pillClicked() {
        guard pillState == .ready else { return }
        onPillClick()
    }

    // MARK: Level metering

    /// Sets the 0...1 target the bars ease toward.
    func setLevelTarget(_ target: Double) { targetLevel = target }

    func startMetering() {
        guard frameTimer == nil else { return }
        smoother.reset()
        targetLevel = 0
        level = 0
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let next = self.smoother.step(toward: self.targetLevel)
                if abs(next - self.level) > 0.001 || (next == 0 && self.level != 0) { self.level = next }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        frameTimer = timer
    }

    func stopMetering() {
        frameTimer?.invalidate()
        frameTimer = nil
        smoother.reset()
        targetLevel = 0
        level = 0
    }

    /// Steps the smoother `frames` times toward `target` without a timer (offscreen renders).
    func settleLevel(toward target: Double, frames: Int = 120) {
        for _ in 0..<frames { level = smoother.step(toward: target) }
    }

    // MARK: Hover and tooltip (tooltip appears 150 ms after hover)

    func setHovering(_ h: Bool) {
        guard h != hovering else { return }
        hovering = h
        tooltipTask?.cancel()
        if h {
            tooltipTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard let self, !Task.isCancelled, self.hovering else { return }
                self.tooltip = self.hoverTooltip
            }
        } else {
            tooltip = nil
        }
    }

    /// Re-reads the tooltip after a phase change while the pointer is still over the pill.
    func refreshTooltip() {
        if pillState != .handsFree { hoveredButton = nil }
        guard hovering else { return }
        tooltip = hoverTooltip
    }

    /// A hovered hands-free button's tooltip, else the pill's own.
    private var hoverTooltip: FlowPillTooltip? {
        if let hoveredButton, pillState == .handsFree {
            return FlowPillTooltip(text: hoveredButton.tooltip, keyLabel: nil)
        }
        return defaultTooltip
    }

    var defaultTooltip: FlowPillTooltip? {
        guard notice == nil else { return nil }
        switch pillState {
        case .ready, .resting:
            if let hold = holdKeyLabel { return FlowPillTooltip(text: "Click or hold {key} to talk", keyLabel: hold) }
            guard let key = toggleKeyLabel else { return FlowPillTooltip(text: "Click to talk", keyLabel: nil) }
            return FlowPillTooltip(text: "Click or press {key} to talk", keyLabel: key)
        case .warmingUp:
            return FlowPillTooltip(text: "Getting ready, one moment", keyLabel: nil)
        case .unavailable:
            if case .failed(let message) = engineStatus, !message.isEmpty {
                return FlowPillTooltip(text: message, keyLabel: nil)
            }
            return FlowPillTooltip(text: "Dictation isn't available right now", keyLabel: nil)
        case .handsFree:
            // A fresh press of the dictation key ends hands-free; the toggle
            // shortcut does too, so it is the fallback when hold is off.
            guard let key = holdKeyLabel ?? toggleKeyLabel else { return nil }
            return FlowPillTooltip(text: "Press {key} to finish", keyLabel: key)
        default:
            return nil
        }
    }

    /// The notice's close button: hides the card and the error look with it.
    func closeNotice() {
        if let notice { onNoticeClosed(notice) }
        notice = nil
        showingError = false
    }

    /// The pointer moved onto or off the cancel or stop button (the
    /// controller's 30 Hz poll; SwiftUI hover never reaches this panel).
    /// That button's tooltip replaces the pill's own while it is over it.
    func setHoveredNoticePart(_ part: FlowPillNoticePart?) {
        guard part != hoveredNoticePart else { return }
        hoveredNoticePart = part
    }

    func setHoveredButton(_ button: FlowPillButton?) {
        guard button != hoveredButton else { return }
        hoveredButton = button
        tooltip = hovering || button != nil ? hoverTooltip : nil
    }
}

/// The notice card and its two buttons.
enum FlowPillNoticePart: Hashable { case card, action, close }

/// Mirror of the app's `RecordingTriggerMode`, so the pill sources compile
/// on their own (snapshot tool) without the shortcut models.
enum RecordingTriggerModeLite: Equatable { case hold, toggle }
