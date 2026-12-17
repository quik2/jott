import AppKit
import Combine
import Foundation
import SwiftUI

/// Drives the Jott pill: a floating glass pebble centred 14 pt above the Dock
/// that is always visible once setup is complete (a 44 x 14 pebble when idle).
/// Views and window live in `Sources/FlowPill/`; this class keeps the method
/// names AppState has always called and maps them onto pill states.
///
/// Every method may be called from any thread; work hops to the main queue.
final class RecordingOverlayManager: @unchecked Sendable {
    var onStopButtonPressed: (() -> Void)?
    var onCancelButtonPressed: (() -> Void)?
    /// Clicking the ready (hovered) pill: starts hands-free dictation.
    var onPillClicked: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onPasteLastTranscript: (() -> Void)?
    /// Whether "Paste last transcript" belongs in the context menu right now.
    var canPasteLastTranscript: (() -> Bool)?

    /// The island (UserDefaults `island_enabled`, on by default in this
    /// build): the pill grows into Jott itself. Off: today's pill exactly.
    let islandEnabled: Bool = {
        UserDefaults.standard.register(defaults: ["island_enabled": true])
        return UserDefaults.standard.bool(forKey: "island_enabled")
    }()
    /// The window's services, for the island's card (set by the app
    /// delegate before the first pill is drawn).
    var islandServices: (@MainActor () -> JotServices?)?
    /// Fills in what the island's actions do (paste, copy, About...).
    var configureIsland: (@MainActor (IslandModel) -> Void)?
    /// Whether a dictation is being transcribed or delivered (AppState).
    var isProcessing: (@MainActor () -> Bool)?

    /// Main-thread only. `controller` is nil while the island draws the pill.
    private var pill: (model: FlowPillModel, controller: FlowPillController?)?
    private var island: (model: IslandModel, controller: IslandController)?
    private var islandCancellables: [AnyCancellable] = []
    /// A peek of the island's own ("Copied · ⌘V", "Didn't catch that").
    private var islandPeek: IslandPeek?
    private var islandPeekToken: UUID?
    private var errorToken: UUID?
    /// Guards the delayed return to rest after `showSuccess()`.
    private var successToken: UUID?
    /// The card from `showActionNotice` and what its close button does.
    private var actionNotice: (id: UUID, onClose: () -> Void)?
    /// Guards the timed removal of `showHint`'s hint.
    private var hintToken: UUID?
    /// An error that arrived while a card with an action (Undo) was up; it
    /// is shown when that card goes, never over it.
    private var deferredError: String?

    /// Maximum length of an error message in the notice card.
    private static let maxToastMessageLength = 90
    /// How long `showError` keeps its card up before returning to rest.
    private static let errorDisplayDuration: TimeInterval = 6

    // MARK: Idle bar

    /// Shows or hides the resting pill (the bar still appears for dictation,
    /// errors and notices either way).
    func setIdleBarEnabled(_ enabled: Bool) {
        onMain { pill in pill.model.idleBarEnabled = enabled }
    }

    /// Key-chip labels from the configured shortcuts (nil when a shortcut is disabled).
    func setShortcutLabels(hold: String?, toggle: String?) {
        onMain { pill in
            pill.model.holdKeyLabel = hold
            pill.model.toggleKeyLabel = toggle
            pill.model.refreshTooltip()
        }
    }

    // MARK: Dictation states

    func showInitializing(mode: RecordingTriggerMode = .hold) {
        onMain { pill in
            self.beginRecording(pill.model, mode: mode, micActive: false)
        }
    }

    /// `showsRecordingTimer` is accepted for call-site compatibility; the pill has no timer.
    func showRecording(
        mode: RecordingTriggerMode = .hold,
        startedAt: ContinuousClock.Instant = .now,
        showsRecordingTimer: Bool
    ) {
        onMain { pill in
            self.beginRecording(pill.model, mode: mode, micActive: true)
        }
    }

    func transitionToRecording(
        mode: RecordingTriggerMode = .hold,
        startedAt: ContinuousClock.Instant = .now,
        showsRecordingTimer: Bool
    ) {
        showRecording(mode: mode, startedAt: startedAt,
                      showsRecordingTimer: showsRecordingTimer)
    }

    /// Hold latched into toggle (or set before recording starts).
    func setRecordingTriggerMode(_ mode: RecordingTriggerMode, animated: Bool) {
        onMain { pill in
            pill.model.triggerMode = Self.lite(mode)
            pill.model.refreshTooltip()
        }
    }

    /// `level` is `AudioRecorder.audioLevel` (0...1 after `LiveAudioLevelNormalizer`).
    func updateAudioLevel(_ level: Float) {
        let target = FlowPillLevelMapping.target(forNormalizedLevel: level)
        onMain { pill in pill.model.setLevelTarget(target) }
    }

    func showTranscribing() {
        onMain { pill in
            self.successToken = nil
            let model = pill.model
            model.stopMetering()
            model.micActive = true
            model.phase = .processing
            model.refreshTooltip()
        }
    }

    /// The text landed. The pasted text is the confirmation, so the pill just
    /// returns to rest: no check mark after every dictation.
    func showSuccess() {
        onMain { pill in
            self.errorToken = nil
            self.successToken = nil
            let model = pill.model
            model.stopMetering()
            model.showingError = false
            model.notice = nil
            self.resetToIdle(model)
        }
    }

    /// Error pill (an exclamation that shakes once) with no message; AppState dismisses it.
    func showFailureIndicator() {
        onMain { pill in
            self.errorToken = nil
            self.resetToIdle(pill.model)
            pill.model.showingError = true
        }
    }

    /// Error pill plus the message as a notice card, then back to rest after 6 s.
    func showError(_ message: String) {
        let truncated: String = {
            if message.count <= Self.maxToastMessageLength { return message }
            let cutoff = message.index(message.startIndex, offsetBy: Self.maxToastMessageLength - 1)
            return String(message[..<cutoff]) + "…"
        }()
        onMain { pill in
            // A card that carries an action is never replaced by a notice.
            if pill.model.notice?.action != nil {
                self.deferredError = truncated
                return
            }
            let token = UUID()
            self.errorToken = token
            self.resetToIdle(pill.model)
            pill.model.showingError = true
            pill.model.notice = FlowPillNotice(status: .error, title: truncated)
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.errorDisplayDuration) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.errorToken == token, let pill = self.pill else { return }
                    self.errorToken = nil
                    self.resetToIdle(pill.model)
                }
            }
        }
    }

    /// A notice card with one action ("Dictation cancelled" / "Undo"), above
    /// the resting pill: the same card as the error notices, without the
    /// error pill. Pressing the action removes the card first; the close
    /// button calls `onClose`. The caller removes it with
    /// `dismissActionNotice(token:)` when its time is up.
    func showActionNotice(
        _ title: String,
        actionTitle: String,
        token: UUID,
        onAction: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        onMain { pill in
            self.errorToken = nil
            self.resetToIdle(pill.model)
            self.actionNotice = (token, onClose)
            let model = pill.model
            model.notice = FlowPillNotice(id: token, status: .info, title: title, action: .init(title: actionTitle) { [weak self] in
                if model.notice?.id == token { model.notice = nil }
                self?.actionNotice = nil
                onAction()
                self?.showDeferredError()
            })
        }
    }

    func dismissActionNotice(token: UUID) {
        onMain { pill in
            if self.actionNotice?.id == token { self.actionNotice = nil }
            if pill.model.notice?.id == token { pill.model.notice = nil }
            self.showDeferredError()
        }
    }

    /// The action card went: an error that waited for it is shown now.
    @MainActor private func showDeferredError() {
        guard let message = deferredError, pill?.model.notice?.action == nil else { return }
        deferredError = nil
        showError(message)
    }

    /// A tooltip-style hint (`{key}` drawn as the key chip) for `duration`
    /// seconds, whatever the pointer does. Not an error: the pill stays at rest.
    func showHint(_ text: String, keyLabel: String?, for duration: TimeInterval) {
        onMain { pill in
            let token = UUID()
            self.hintToken = token
            pill.model.hint = FlowPillTooltip(text: text, keyLabel: keyLabel)
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.hintToken == token, let pill = self.pill else { return }
                    self.hintToken = nil
                    pill.model.hint = nil
                }
            }
        }
    }

    /// The speech engine's readiness. While `.loading` (about 10 s on a first
    /// launch) the resting pebble's slot slowly fills with the accent; `.failed`
    /// leaves an empty slot whose tooltip explains, instead of an alarming badge.
    func setEngineStatus(_ status: FlowPillEngineStatus) {
        onMain { pill in
            pill.model.engineStatus = status
            pill.model.refreshTooltip()
        }
    }

    /// Forces Reduce Motion / Reduce Transparency for the pill (preview tool);
    /// nil follows the system setting.
    func setAccessibilityOverrides(reduceMotion: Bool?, reduceTransparency: Bool?) {
        onMain { pill in
            pill.model.reduceMotionOverride = reduceMotion
            pill.model.reduceTransparencyOverride = reduceTransparency
        }
    }

    /// The pill from the app's real state (`AppState.syncPill`): while
    /// recording it is left alone (the recording calls own it); while
    /// dictations are transcribing or waiting to be typed it shows
    /// processing; otherwise `notice` is shown as an error card, or a
    /// recording or processing look goes back to rest. A card already up
    /// (such as "Undo") is never removed here.
    func settle(recording: Bool, busy: Bool, notice: String?) {
        if let notice, !recording, !busy {
            showError(notice)
            return
        }
        onMain { pill in
            let model = pill.model
            guard !recording else { return }
            if busy {
                guard model.phase != .processing else { return }
                self.successToken = nil
                model.stopMetering()
                model.micActive = true
                model.phase = .processing
                model.refreshTooltip()
                return
            }
            guard model.phase == .recording || model.phase == .processing || model.phase == .success else { return }
            // Back to rest without touching a card that is up (removing and
            // re-adding it would replay its entrance and move its buttons).
            self.successToken = nil
            model.stopMetering()
            model.phase = .idle
            model.micActive = false
            model.showingError = false
            model.refreshTooltip()
        }
    }

    /// Returns the pill to rest. The window stays up.
    func dismiss() {
        onMain { pill in
            self.errorToken = nil
            self.resetToIdle(pill.model)
        }
    }

    #if JOT_ACCEPTANCE
    @MainActor var acceptancePillModel: FlowPillModel? { pill?.model }

    @MainActor func acceptanceGeometry() -> [String: Any] {
        pill?.controller?.acceptanceGeometry ?? ["error": "no pill"]
    }
    #endif

    // MARK: Private

    @MainActor
    private func beginRecording(_ model: FlowPillModel, mode: RecordingTriggerMode, micActive: Bool) {
        clearIslandPeek()
        errorToken = nil
        successToken = nil
        hintToken = nil
        // An error held back behind an action card is stale once a new recording starts.
        deferredError = nil
        model.hint = nil
        model.showingError = false
        model.notice = nil
        model.triggerMode = Self.lite(mode)
        model.micActive = micActive
        model.phase = .recording
        model.startMetering()
        model.refreshTooltip()
    }

    @MainActor
    private func resetToIdle(_ model: FlowPillModel) {
        successToken = nil
        model.stopMetering()
        model.phase = .idle
        model.micActive = false
        model.showingError = false
        model.notice = nil
        model.refreshTooltip()
    }

    private static func lite(_ mode: RecordingTriggerMode) -> RecordingTriggerModeLite {
        mode == .toggle ? .toggle : .hold
    }

    private func onMain(_ body: @escaping @MainActor ((model: FlowPillModel, controller: FlowPillController?)) -> Void) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                body(self.ensurePill())
            }
        }
    }

    @MainActor
    private func ensurePill() -> (model: FlowPillModel, controller: FlowPillController?) {
        if let pill { return pill }
        FlowPillFonts.registerBundled()
        let model = FlowPillModel()
        model.idleBarEnabled = false
        model.onPillClick = { [weak self] in self?.onPillClicked?() }
        model.onStop = { [weak self] in self?.onStopButtonPressed?() }
        model.onCancel = { [weak self] in self?.onCancelButtonPressed?() }
        model.onNoticeClosed = { [weak self] notice in
            guard let self, let action = self.actionNotice, action.id == notice.id else { return }
            self.actionNotice = nil
            action.onClose()
            DispatchQueue.main.async { MainActor.assumeIsolated { self.showDeferredError() } }
        }
        if islandEnabled, let services = islandServices?() {
            let made = (model: model, controller: FlowPillController?.none)
            pill = made
            makeIsland(mirroring: model, services: services)
            return made
        }
        let controller = FlowPillController(model: model)
        controller.menuItems = { [weak self] in
            guard let self else { return [] }
            var items: [FlowPillController.MenuItem] = []
            if let open = self.onOpenSettings {
                items.append(.init(title: "Settings…", symbol: "gearshape", action: open))
            }
            if let paste = self.onPasteLastTranscript, self.canPasteLastTranscript?() ?? true {
                items.append(.init(title: "Paste last transcript", symbol: "doc.on.clipboard", action: paste))
            }
            return items
        }
        controller.show()
        pill = (model, controller)
        return (model, controller)
    }

    // MARK: The island

    /// Island only; main thread. Whether it is open, and whether one of its
    /// fields has the cursor (then fn dictates into that field).
    @MainActor var isIslandOpen: Bool { island?.model.isOpen ?? false }

    /// Main thread (the event tap runs there): the island is open and has
    /// the keyboard.
    func islandHasKeyboard() -> Bool {
        guard islandEnabled, Thread.isMainThread else { return false }
        return MainActor.assumeIsolated { isIslandOpen }
    }

    func toggleIsland() {
        onMain { _ in self.island?.controller.toggle() }
    }

    func openIsland(_ view: IslandView? = nil) {
        onMain { _ in self.island?.controller.open(view) }
    }

    func closeIsland() {
        onMain { _ in self.island?.controller.close() }
    }

    /// "Copied · ⌘V", "Didn't catch that · Retry"...: never the words. It
    /// leaves after 10 s, on ⌘V, the next fn, an app switch or a click.
    func showIslandPeek(_ peek: IslandPeek) {
        onMain { _ in
            guard self.island != nil else { return }
            let token = UUID()
            self.islandPeekToken = token
            self.islandPeek = peek
            self.mirror()
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.islandPeekToken == token else { return }
                    self.clearIslandPeek()
                }
            }
        }
    }

    func dismissIslandPeek() {
        onMain { _ in self.clearIslandPeek() }
    }

    /// ⌘V from the keyboard: a "Copied" peek has done its job.
    func pasteKeyPressed() {
        onMain { _ in
            if self.islandPeek == .copied || self.islandPeek == .secureField { self.clearIslandPeek() }
        }
    }

    func setBlocker(_ blocker: IslandBlocker?) {
        onMain { _ in
            guard let model = self.island?.model, model.blocker != blocker else { return }
            model.blocker = blocker
        }
    }


    @MainActor private func clearIslandPeek() {
        islandPeekToken = nil
        guard islandPeek != nil else { return }
        islandPeek = nil
        mirror()
    }

    @MainActor private func makeIsland(mirroring flow: FlowPillModel, services: JotServices) {
        let model = IslandModel(services: services)
        let controller = IslandController(model: model)
        controller.onSnooze = { [weak flow] in
            flow?.snoozed = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 3600) { MainActor.assumeIsolated { flow?.snoozed = false } }
        }
        controller.onAppSwitch = { [weak self] in self?.clearIslandPeek() }
        controller.onOpened = { [weak self] in self?.clearIslandPeek() }
        controller.isProcessing = { [weak self] in self?.isProcessing?() ?? false }
        configureIsland?(model)
        model.actions.cancelHandsFree = { [weak flow] in flow?.onCancel() }
        model.actions.stopHandsFree = { [weak flow] in flow?.onStop() }
        model.actions.noticeAction = { [weak flow] in
            if let action = flow?.notice?.action { action.handler() }
        }
        island = (model, controller)
        flow.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.mirror() } }
        }.store(in: &islandCancellables)
        mirror()
        controller.show()
    }

    /// The pill's state machine (FlowPillModel, which every method above
    /// drives) shown as the island: no check mark after a dictation.
    @MainActor private func mirror() {
        guard let flow = pill?.model, let island else { return }
        let model = island.model, controller = island.controller
        let state: IslandPillState
        if flow.isInvisible {
            state = .hidden
        } else if flow.showingError, flow.notice == nil {
            state = .error
        } else {
            switch flow.phase {
            case .idle, .success:
                switch flow.engineStatus {
                case .loading: state = .warmingUp
                case .failed: state = .unavailable
                case .ready: state = .rest
                }
            case .recording: state = .listening(handsFree: flow.triggerMode == .toggle, micReady: flow.micActive)
            case .processing: state = .processing
            }
        }
        if model.pill != state {
            let wasProcessing = model.pill == .processing
            model.pill = state
            if state != .processing {
                if wasProcessing { controller.processingEnded() }
            }
        }
        if model.voiceLevel != flow.level { model.voiceLevel = flow.level }
        let noticePeek = flow.notice.map { Self.islandPeek(for: $0) }
        let peek = islandPeek ?? noticePeek
        if model.peek != peek { model.peek = model.isOpen ? nil : peek }
    }

    /// The app's notice sentences, as the island says them.
    private static func islandPeek(for notice: FlowPillNotice) -> IslandPeek {
        if notice.title.hasPrefix("Microphone disconnected") { return .micLost }
        if notice.title.hasPrefix("Copied.") { return .copied }
        return .notice(notice.title, action: notice.action?.title)
    }
}
