import Foundation

enum DictationShortcutAction: Equatable {
    case start(RecordingTriggerMode)
    case stop
    case switchedToToggle
}

/// Hands-free (toggle mode) can be entered three ways: the toggle shortcut,
/// Space pressed while holding the hold key (the latch), or a click on the
/// pill. It ends with the toggle shortcut, the pill's stop button, or a fresh
/// press of the hold key on its own. That press only counts once the hold and
/// toggle shortcuts have both been let go since hands-free began, so letting
/// go of a chord such as fn + Command (fn becomes "held alone" for a moment)
/// never ends it.
final class DictationShortcutSessionController {
    private(set) var activeMode: RecordingTriggerMode?
    private(set) var toggleStopArmed = false
    private(set) var holdStopArmed = false
    /// Physical state of each shortcut, tracked from every event (even with
    /// no session) so hands-free knows what is still held when it begins.
    private(set) var holdIsHeld = false
    private(set) var toggleIsHeld = false
    /// A session ended while a shortcut was still held (fn + Command
    /// finishing hands-free also presses fn): nothing starts again until
    /// every shortcut key has been let go. Without this, the rest of the
    /// finishing chord would start a new dictation at once.
    private(set) var awaitingRelease = false
    /// Numbers each session (a dictation started by a shortcut or by hand).
    /// The controller runs inside the event tap; AppState acts a run-loop
    /// turn later, by which time a second event may already have ended this
    /// session and started the next. Deferred work names the session it
    /// belongs to and is applied only while that session is still current
    /// (`isCurrent`, `reset(ifSession:)`).
    private(set) var session: UInt64 = 0

    /// `id` is the session in progress.
    func isCurrent(_ id: UInt64) -> Bool { activeMode != nil && session == id }

    /// Ends the session only if it is still `id`; a newer one is left alone.
    func reset(ifSession id: UInt64) {
        guard isCurrent(id) else { return }
        reset()
    }

    /// A Space pressed now (with the hold key down) would latch hands-free.
    var acceptsLatch: Bool { activeMode == .hold }

    func handle(event: ShortcutEvent, isTranscribing: Bool) -> DictationShortcutAction? {
        // Paste Again is handled before this controller runs; if it ever
        // reaches here, treat as a no-op so dictation state is unaffected.
        if event == .copyAgainTriggered || event == .openIslandTriggered { return nil }

        switch event {
        case .holdActivated: holdIsHeld = true
        case .holdDeactivated: holdIsHeld = false
        case .toggleActivated: toggleIsHeld = true
        case .toggleDeactivated: toggleIsHeld = false
        case .copyAgainTriggered, .openIslandTriggered, .latchActivated: break
        }
        if awaitingRelease && !holdIsHeld && !toggleIsHeld { awaitingRelease = false }

        if activeMode == nil {
            guard !isTranscribing, !awaitingRelease else { return nil }
            switch event {
            case .toggleActivated:
                session &+= 1
                activeMode = .toggle
                toggleStopArmed = false
                holdStopArmed = false
                return .start(.toggle)
            case .holdActivated:
                session &+= 1
                activeMode = .hold
                toggleStopArmed = false
                holdStopArmed = false
                return .start(.hold)
            case .holdDeactivated, .toggleDeactivated, .latchActivated:
                return nil
            case .copyAgainTriggered, .openIslandTriggered:
                return nil
            }
        }

        guard let mode = activeMode else { return nil }

        switch mode {
        case .hold:
            switch event {
            case .toggleActivated:
                enterHandsFree()
                return .switchedToToggle
            case .latchActivated:
                enterHandsFree()
                return .switchedToToggle
            case .holdDeactivated:
                reset()
                return .stop
            case .holdActivated, .toggleDeactivated:
                return nil
            case .copyAgainTriggered, .openIslandTriggered:
                return nil
            }

        case .toggle:
            switch event {
            case .toggleDeactivated:
                toggleStopArmed = true
                if !holdIsHeld { holdStopArmed = true }
                return nil
            case .toggleActivated:
                guard toggleStopArmed else { return nil }
                reset()
                return .stop
            case .holdDeactivated:
                if !toggleIsHeld { holdStopArmed = true }
                return nil
            case .holdActivated:
                guard holdStopArmed else { return nil }
                reset()
                return .stop
            case .latchActivated:
                return nil
            case .copyAgainTriggered, .openIslandTriggered:
                return nil
            }
        }
    }

    /// A dictation started without a shortcut (a click on the pill, the menu).
    /// Hands-free arms exactly as the other ways in do: a shortcut that is not
    /// being held finishes it on its first press.
    @discardableResult
    func beginManual(mode: RecordingTriggerMode) -> UInt64 {
        session &+= 1
        if mode == .toggle {
            enterHandsFree()
        } else {
            activeMode = .hold
            toggleStopArmed = false
            holdStopArmed = false
        }
        return session
    }

    func forceToggleMode() {
        enterHandsFree()
    }

    /// Ends the session. The held-key tracking is physical state, so it
    /// stays; a shortcut still held must be let go before the next start.
    func reset() {
        if activeMode != nil, holdIsHeld || toggleIsHeld { awaitingRelease = true }
        activeMode = nil
        toggleStopArmed = false
        holdStopArmed = false
    }

    private func enterHandsFree() {
        activeMode = .toggle
        toggleStopArmed = !toggleIsHeld
        holdStopArmed = !holdIsHeld && !toggleIsHeld
    }
}
