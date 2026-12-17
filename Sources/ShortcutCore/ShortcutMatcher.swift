import Foundation

enum ShortcutInputEvent: Equatable {
    case modifierChanged(keyCode: UInt16, isDown: Bool)
    case modifierSnapshot(Set<UInt16>)
    case keyChanged(keyCode: UInt16, isDown: Bool, isRepeat: Bool)
    case backendReset
}

enum ShortcutConsumeDecision: Equatable {
    case consume
    case passthrough
}

struct ShortcutInputState: Equatable {
    var pressedKeyCodes: Set<UInt16> = []
    var pressedModifierKeyCodes: Set<UInt16> = []
    var holdIsActive = false
    var toggleIsActive = false
    var copyAgainIsActive = false
    var openIslandIsActive = false
    /// A latch Space key-down was swallowed; its repeats and key-up are
    /// swallowed too, then this clears.
    var latchKeyIsDown = false
    /// Another key or modifier went down while the hold binding was active,
    /// so this press of the hold key is part of a chord (fn + an arrow,
    /// fn + Command ...), not a tap. Cleared when the hold binding activates.
    var holdChordSeen = false

    var currentModifiers: ShortcutModifiers {
        ShortcutBinding.modifiers(for: pressedModifierKeyCodes)
    }

    func hasPressedShortcutInputs(configuration: ShortcutConfiguration) -> Bool {
        let currentModifiers = currentModifiers
        let keyReferenceHeld = pressedKeyCodes.contains { keyCode in
            let isHoldKey = configuration.hold.kind == .key && configuration.hold.keyCode == keyCode
            let isToggleKey = configuration.toggle.kind == .key && configuration.toggle.keyCode == keyCode
            let isOneShotKey = configuration.oneShots.contains { $0.kind == .key && $0.keyCode == keyCode }
            return isHoldKey || isToggleKey || isOneShotKey
        }
        if keyReferenceHeld {
            return true
        }

        if configuration.hold.referencesPressedModifiers(
            pressedModifierKeyCodes: pressedModifierKeyCodes,
            currentModifiers: currentModifiers,
            permittedAdditionalExactMatchModifiers: configuration.permittedAdditionalExactMatchModifiers
        ) {
            return true
        }

        if configuration.toggle.referencesPressedModifiers(
            pressedModifierKeyCodes: pressedModifierKeyCodes,
            currentModifiers: currentModifiers,
            permittedAdditionalExactMatchModifiers: configuration.permittedAdditionalExactMatchModifiers
        ) {
            return true
        }

        for binding in configuration.oneShots where binding.referencesPressedModifiers(
            pressedModifierKeyCodes: pressedModifierKeyCodes,
            currentModifiers: currentModifiers,
            permittedAdditionalExactMatchModifiers: configuration.permittedAdditionalExactMatchModifiers
        ) {
            return true
        }

        return false
    }
}

struct ShortcutMatchResult: Equatable {
    let state: ShortcutInputState
    let emittedEvents: [ShortcutEvent]
    let consumeDecision: ShortcutConsumeDecision
}

enum ShortcutMatcher {
    /// Space. Pressed while the hold key is down it switches to hands-free.
    static let latchKeyCode: UInt16 = 49

    /// `holdSessionIsActive`: a hold-mode dictation is in progress, so a
    /// Space pressed with the hold key down latches it (and is swallowed).
    static func reduce(
        state: ShortcutInputState,
        event: ShortcutInputEvent,
        configuration: ShortcutConfiguration,
        holdSessionIsActive: Bool = false
    ) -> ShortcutMatchResult {
        let result = reduceBindings(
            state: state,
            event: event,
            configuration: configuration,
            holdSessionIsActive: holdSessionIsActive
        )
        var nextState = result.state
        if !state.holdIsActive && nextState.holdIsActive {
            nextState.holdChordSeen = false
        } else if state.holdIsActive && isOtherInput(event, state: state, hold: configuration.hold) {
            nextState.holdChordSeen = true
        }
        guard nextState != result.state else { return result }
        return ShortcutMatchResult(
            state: nextState,
            emittedEvents: result.emittedEvents,
            consumeDecision: result.consumeDecision
        )
    }

    /// A key or modifier going down that is not the hold binding's own key.
    private static func isOtherInput(
        _ event: ShortcutInputEvent,
        state: ShortcutInputState,
        hold: ShortcutBinding
    ) -> Bool {
        switch event {
        case .keyChanged(let keyCode, let isDown, let isRepeat):
            return isDown && !isRepeat && !(hold.kind == .key && hold.keyCode == keyCode)
        case .modifierChanged(let keyCode, let isDown):
            return isDown && keyCode != hold.keyCode && !state.pressedModifierKeyCodes.contains(keyCode)
        case .modifierSnapshot(let codes):
            return !codes.subtracting(state.pressedModifierKeyCodes).subtracting([hold.keyCode]).isEmpty
        case .backendReset:
            return false
        }
    }

    private static func reduceBindings(
        state: ShortcutInputState,
        event: ShortcutInputEvent,
        configuration: ShortcutConfiguration,
        holdSessionIsActive: Bool
    ) -> ShortcutMatchResult {
        if let latchResult = reduceLatchKey(
            state: state,
            event: event,
            configuration: configuration,
            holdSessionIsActive: holdSessionIsActive
        ) {
            return latchResult
        }

        switch event {
        case .backendReset:
            return reduceBackendReset(state: state, configuration: configuration)

        case .modifierSnapshot(let pressedModifierKeyCodes):
            var nextState = state
            nextState.pressedModifierKeyCodes = pressedModifierKeyCodes

            let emittedEvents = updateActiveBindings(in: &nextState, configuration: configuration)
            return ShortcutMatchResult(
                state: nextState,
                emittedEvents: emittedEvents,
                consumeDecision: emittedEvents.isEmpty ? .passthrough : .consume
            )

        case .modifierChanged(let keyCode, let isDown):
            let shouldConsumeBefore = shouldConsumeModifierEvent(
                for: keyCode,
                state: state,
                configuration: configuration
            )

            var nextState = state
            if isDown {
                nextState.pressedModifierKeyCodes.insert(keyCode)
            } else {
                nextState.pressedModifierKeyCodes.remove(keyCode)
            }

            let shouldConsumeAfter = shouldConsumeModifierEvent(
                for: keyCode,
                state: nextState,
                configuration: configuration
            )
            let emittedEvents = updateActiveBindings(in: &nextState, configuration: configuration)
            return ShortcutMatchResult(
                state: nextState,
                emittedEvents: emittedEvents,
                consumeDecision: (shouldConsumeBefore || shouldConsumeAfter) ? .consume : .passthrough
            )

        case .keyChanged(let keyCode, let isDown, let isRepeat):
            let shouldConsumeBefore = shouldConsumeKeyEvent(
                for: keyCode,
                state: state,
                configuration: configuration
            )

            var nextState = state
            if isRepeat {
                return ShortcutMatchResult(
                    state: nextState,
                    emittedEvents: [],
                    consumeDecision: shouldConsumeBefore ? .consume : .passthrough
                )
            }

            if isDown {
                nextState.pressedKeyCodes.insert(keyCode)
            } else {
                nextState.pressedKeyCodes.remove(keyCode)
            }

            let shouldConsumeAfter = shouldConsumeKeyEvent(
                for: keyCode,
                state: nextState,
                configuration: configuration
            )
            let emittedEvents = updateActiveBindings(in: &nextState, configuration: configuration)
            return ShortcutMatchResult(
                state: nextState,
                emittedEvents: emittedEvents,
                consumeDecision: (shouldConsumeBefore || shouldConsumeAfter) ? .consume : .passthrough
            )
        }
    }

    /// The Space latch, or nil when the event is not the latch key's to
    /// handle (any other key, or a Space that should reach the app). Only a
    /// Space key-down with the hold binding active during a hold dictation is
    /// taken, plus that same key's repeats and key-up.
    private static func reduceLatchKey(
        state: ShortcutInputState,
        event: ShortcutInputEvent,
        configuration: ShortcutConfiguration,
        holdSessionIsActive: Bool
    ) -> ShortcutMatchResult? {
        guard case .keyChanged(let keyCode, let isDown, let isRepeat) = event,
              keyCode == latchKeyCode else { return nil }

        if state.latchKeyIsDown {
            var nextState = state
            if !isDown { nextState.latchKeyIsDown = false }
            return ShortcutMatchResult(state: nextState, emittedEvents: [], consumeDecision: .consume)
        }

        let spaceIsABinding = ([configuration.hold, configuration.toggle] + configuration.oneShots).contains {
            $0.kind == .key && $0.keyCode == latchKeyCode
        }
        guard isDown, !isRepeat, holdSessionIsActive, state.holdIsActive, !spaceIsABinding else {
            return nil
        }

        var nextState = state
        nextState.latchKeyIsDown = true
        return ShortcutMatchResult(state: nextState, emittedEvents: [.latchActivated], consumeDecision: .consume)
    }

    private static func reduceBackendReset(
        state: ShortcutInputState,
        configuration: ShortcutConfiguration
    ) -> ShortcutMatchResult {
        var nextState = state
        nextState.pressedKeyCodes.removeAll()
        nextState.pressedModifierKeyCodes.removeAll()
        nextState.latchKeyIsDown = false
        let emittedEvents = updateActiveBindings(in: &nextState, configuration: configuration)
        return ShortcutMatchResult(
            state: nextState,
            emittedEvents: emittedEvents,
            consumeDecision: .passthrough
        )
    }

    private static func updateActiveBindings(
        in state: inout ShortcutInputState,
        configuration: ShortcutConfiguration
    ) -> [ShortcutEvent] {
        let previousHold = state.holdIsActive
        let previousToggle = state.toggleIsActive
        let previousCopyAgain = state.copyAgainIsActive
        let previousOpenIsland = state.openIslandIsActive

        state.holdIsActive = bindingIsActive(configuration.hold, state: state, configuration: configuration)
        state.toggleIsActive = bindingIsActive(configuration.toggle, state: state, configuration: configuration)
        state.copyAgainIsActive = bindingIsActive(configuration.copyAgain, state: state, configuration: configuration)
        state.openIslandIsActive = bindingIsActive(configuration.openIsland, state: state, configuration: configuration)

        var events = emitChanges(
            previousHold: previousHold,
            previousToggle: previousToggle,
            previousCopyAgain: previousCopyAgain,
            currentHold: state.holdIsActive,
            currentToggle: state.toggleIsActive,
            currentCopyAgain: state.copyAgainIsActive,
            configuration: configuration
        )
        // Open Jott is a one-shot too; it goes first so a hold session it
        // interrupts is known to be a chord before anything else is acted on.
        if !previousOpenIsland && state.openIslandIsActive {
            events.insert(.openIslandTriggered, at: 0)
        }
        return events
    }

    private static func emitChanges(
        previousHold: Bool,
        previousToggle: Bool,
        previousCopyAgain: Bool,
        currentHold: Bool,
        currentToggle: Bool,
        currentCopyAgain: Bool,
        configuration: ShortcutConfiguration
    ) -> [ShortcutEvent] {
        var activations: [(ShortcutEvent, Int)] = []
        var deactivations: [(ShortcutEvent, Int)] = []

        if !previousHold && currentHold {
            activations.append((.holdActivated, configuration.hold.specificityScore))
        }
        if !previousToggle && currentToggle {
            activations.append((.toggleActivated, configuration.toggle.specificityScore))
        }
        // Paste Again is a one-shot: fire on the leading edge only.
        if !previousCopyAgain && currentCopyAgain {
            activations.append((.copyAgainTriggered, configuration.copyAgain.specificityScore))
        }
        if previousHold && !currentHold {
            deactivations.append((.holdDeactivated, configuration.hold.specificityScore))
        }
        if previousToggle && !currentToggle {
            deactivations.append((.toggleDeactivated, configuration.toggle.specificityScore))
        }

        let orderedActivations = activations.sorted(by: { $0.1 > $1.1 }).map(\.0)
        let orderedDeactivations = deactivations.sorted(by: { $0.1 < $1.1 }).map(\.0)
        return orderedActivations + orderedDeactivations
    }

    private static func bindingIsActive(
        _ binding: ShortcutBinding,
        state: ShortcutInputState,
        configuration: ShortcutConfiguration
    ) -> Bool {
        guard !binding.isDisabled else { return false }
        let activeModifiers = state.currentModifiers
        guard binding.modifiersAreActive(
            pressedModifierKeyCodes: state.pressedModifierKeyCodes,
            currentModifiers: activeModifiers,
            permittedAdditionalExactMatchModifiers: configuration.permittedAdditionalExactMatchModifiers
        ) else {
            return false
        }

        switch binding.kind {
        case .disabled:
            return false
        case .key:
            return state.pressedKeyCodes.contains(binding.keyCode)
        case .modifierKey:
            return state.pressedModifierKeyCodes.contains(binding.keyCode)
        }
    }

    private static func shouldConsumeKeyEvent(
        for keyCode: UInt16,
        state: ShortcutInputState,
        configuration: ShortcutConfiguration
    ) -> Bool {
        relevantKeyBindings(for: keyCode, configuration: configuration).contains {
            bindingIsActive($0, state: state, configuration: configuration)
        }
    }

    private static func shouldConsumeModifierEvent(
        for keyCode: UInt16,
        state: ShortcutInputState,
        configuration: ShortcutConfiguration
    ) -> Bool {
        relevantModifierBindings(for: keyCode, configuration: configuration).contains {
            bindingIsActive($0, state: state, configuration: configuration)
        }
    }

    private static func relevantKeyBindings(
        for keyCode: UInt16,
        configuration: ShortcutConfiguration
    ) -> [ShortcutBinding] {
        ([configuration.hold, configuration.toggle] + configuration.oneShots).filter { binding in
            binding.kind == .key && binding.keyCode == keyCode
        }
    }

    private static func relevantModifierBindings(
        for keyCode: UInt16,
        configuration: ShortcutConfiguration
    ) -> [ShortcutBinding] {
        ([configuration.hold, configuration.toggle] + configuration.oneShots).filter { binding in
            switch binding.kind {
            case .key, .modifierKey:
                return modifierEvent(for: keyCode, affects: binding)
            case .disabled:
                return false
            }
        }
    }

    private static func modifierEvent(for keyCode: UInt16, affects binding: ShortcutBinding) -> Bool {
        if binding.keyCode == keyCode {
            return true
        }

        if binding.exactModifierKeyCodes != nil {
            return ShortcutBinding.modifierKeyCodes.contains(keyCode)
        }

        return ShortcutBinding.modifierKeyCodes.contains(keyCode)
            && ShortcutBinding.logicalModifier(forKeyCode: keyCode).map(binding.modifiers.contains) == true
    }
}

private extension ShortcutBinding {
    func modifiersAreActive(
        pressedModifierKeyCodes: Set<UInt16>,
        currentModifiers: ShortcutModifiers,
        permittedAdditionalExactMatchModifiers: ShortcutModifiers
    ) -> Bool {
        guard currentModifiers.isSuperset(of: modifiers) else {
            return false
        }

        guard let exactModifierKeyCodes = exactModifierKeyCodes else {
            return true
        }

        if ShortcutBinding.exactModifierKeyCodesMatch(
            pressedModifierKeyCodes,
            exactModifierKeyCodes: exactModifierKeyCodes,
            permittedAdditionalExactMatchModifiers: permittedAdditionalExactMatchModifiers
        ) {
            return true
        }
        return false
    }

    func referencesPressedModifiers(
        pressedModifierKeyCodes: Set<UInt16>,
        currentModifiers: ShortcutModifiers,
        permittedAdditionalExactMatchModifiers: ShortcutModifiers
    ) -> Bool {
        if let exactModifierKeyCodes = exactModifierKeyCodes {
            if !exactModifierKeyCodes.isDisjoint(with: pressedModifierKeyCodes) {
                return true
            }
            if !permittedAdditionalExactMatchModifiers.isEmpty {
                let additionalModifierKeyCodes = ShortcutBinding.matchingModifierKeyCodes(
                    for: permittedAdditionalExactMatchModifiers
                )
                if !additionalModifierKeyCodes.isDisjoint(with: pressedModifierKeyCodes) {
                    return true
                }
            }
        } else if !modifiers.isDisjoint(with: currentModifiers) {
            return true
        }

        guard kind == .modifierKey else { return false }
        return pressedModifierKeyCodes.contains(keyCode)
    }
}
