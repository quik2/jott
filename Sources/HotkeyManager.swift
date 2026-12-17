import Cocoa

final class HotkeyManager {
    private let backend = GlobalShortcutBackend()
    private var configuration = ShortcutConfiguration(
        hold: .defaultHold,
        toggle: .defaultToggle
    )
    private var inputState = ShortcutInputState()

    var onShortcutEvent: ((ShortcutEvent) -> Void)?
    var onEscapeKeyPressed: (() -> Bool)?
    /// ⌘Z from the keyboard; observed only.
    var onUndoKeyPressed: (() -> Void)?
    /// ⌘V from the keyboard; observed only.
    var onPasteKeyPressed: (() -> Void)?
    /// Asked on every key event: is a hold-mode dictation in progress, so
    /// Space with the hold key down should latch hands-free (and be swallowed)?
    var holdSessionIsActive: (() -> Bool)?

    var currentPressedModifiers: ShortcutModifiers {
        inputState.currentModifiers
    }

    /// Whether the hold key's current (or just released) press was part of a
    /// chord. Read it when `.holdDeactivated` is emitted, before hopping threads.
    var holdChordSeen: Bool {
        inputState.holdChordSeen
    }

    var hasPressedShortcutInputs: Bool {
        inputState.hasPressedShortcutInputs(configuration: configuration)
    }

    func start(configuration: ShortcutConfiguration) throws {
        stop()
        self.configuration = configuration
        backend.onInputEvent = { [weak self] event in
            self?.handleInputEvent(event) ?? .passthrough
        }
        backend.onEscapeKeyPressed = { [weak self] in
            self?.onEscapeKeyPressed?() ?? false
        }
        backend.onUndoKeyPressed = { [weak self] in
            self?.onUndoKeyPressed?()
        }
        backend.onPasteKeyPressed = { [weak self] in
            self?.onPasteKeyPressed?()
        }
        do {
            try backend.start()
        } catch {
            backend.onInputEvent = nil
            backend.onEscapeKeyPressed = nil
            backend.onUndoKeyPressed = nil
            backend.onPasteKeyPressed = nil
            inputState = ShortcutInputState()
            throw error
        }
    }

    func stop() {
        backend.stop()
        backend.onInputEvent = nil
        backend.onEscapeKeyPressed = nil
        backend.onUndoKeyPressed = nil
        backend.onPasteKeyPressed = nil
        inputState = ShortcutInputState()
    }

    deinit {
        stop()
    }

    private func handleInputEvent(_ event: ShortcutInputEvent) -> ShortcutConsumeDecision {
        let result = ShortcutMatcher.reduce(
            state: inputState,
            event: event,
            configuration: configuration,
            holdSessionIsActive: holdSessionIsActive?() ?? false
        )
        inputState = result.state
        for event in result.emittedEvents {
            onShortcutEvent?(event)
        }
        return result.consumeDecision
    }
}
