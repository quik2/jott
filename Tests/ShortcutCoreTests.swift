import Foundation

enum ShortcutCoreTests {
    static func run() {
        testBareFnHoldLifecycle()
        testDefaultShortcutSpecificityOrdering()
        testRightOptionPresetIsSideSpecific()
        testExactModifierMatching()
        testReducerHonorsExactModifierMatching()
        testRepeatedKeyDownDoesNotReactivate()
        testPasteAgainFiresOnLeadingEdgeOnly()
        testBackendResetClearsActiveBindings()
        testBindingMigrationAndIdentity()
        testConflictDetection()
        testHoldSessionControllerLifecycle()
        testToggleSessionControllerLifecycle()
        testHoldToToggleSessionControllerLifecycle()
        testSpaceLatchesHoldIntoHandsFree()
        testLatchedHoldKeyReleaseDoesNotStopAndNextPressStops()
        testSpaceWithoutHoldIsIgnoredAndNotSwallowed()
        testSpaceDuringHandsFreeIsIgnoredAndNotSwallowed()
        testSpaceWithHoldKeyButNoDictationIsNotSwallowed()
        testLatchSpaceRepeatsAreSwallowedButChangeNothing()
        testLatchWorksWithNonFnHoldKey()
        testSpaceAsDictationKeyNeverLatches()
        testBackendResetClearsLatchKey()
        testLatchedSessionStillEndsWithToggleShortcut()
        testToggleChordReleaseDoesNotEndHandsFree()
        testPillStartedHandsFreeEndsWithHoldKey()
        testPillStartedHandsFreeEndsWithOneTogglePress()
        testDeferredResetSparesANewerSession()
        testHoldChordSeen()
    }

    /// A press of the hold key is a chord, not a tap, once anything else goes
    /// down while it is held; a fresh press starts clean.
    private static func testHoldChordSeen() {
        let harness = LatchHarness(configuration: ShortcutConfiguration(hold: .defaultHold, toggle: .disabled))
        harness.send(.modifierChanged(keyCode: fn, isDown: true))
        TestSupport.expect(!harness.state.holdChordSeen, "A bare press is not a chord")
        harness.send(.modifierChanged(keyCode: fn, isDown: false))
        TestSupport.expect(!harness.state.holdChordSeen, "A bare tap stays a tap at release")

        harness.isTranscribing = false
        harness.send(.modifierChanged(keyCode: fn, isDown: true))
        harness.send(.keyChanged(keyCode: 123, isDown: true, isRepeat: false))   // left arrow
        TestSupport.expect(harness.state.holdChordSeen, "fn + an arrow is a chord")
        harness.send(.keyChanged(keyCode: 123, isDown: false, isRepeat: false))
        harness.send(.modifierChanged(keyCode: fn, isDown: false))
        TestSupport.expect(harness.state.holdChordSeen, "Still a chord when the hold key is let go")

        harness.isTranscribing = false
        harness.send(.modifierChanged(keyCode: fn, isDown: true))
        TestSupport.expect(!harness.state.holdChordSeen, "A new press of the hold key starts clean")
        harness.send(.modifierChanged(keyCode: 55, isDown: true))                 // Command
        TestSupport.expect(harness.state.holdChordSeen, "fn + Command is a chord")
        harness.send(.modifierChanged(keyCode: 55, isDown: false))
        harness.send(.modifierChanged(keyCode: fn, isDown: false))

        // A key repeat or key-up alone is not a new input.
        var state = ShortcutInputState()
        let configuration = ShortcutConfiguration(hold: .defaultHold, toggle: .disabled)
        state = ShortcutMatcher.reduce(state: state, event: .modifierChanged(keyCode: fn, isDown: true),
                                       configuration: configuration).state
        state = ShortcutMatcher.reduce(state: state, event: .keyChanged(keyCode: 0, isDown: false, isRepeat: false),
                                       configuration: configuration).state
        state = ShortcutMatcher.reduce(state: state, event: .keyChanged(keyCode: 0, isDown: true, isRepeat: true),
                                       configuration: configuration).state
        TestSupport.expect(!state.holdChordSeen, "Key-ups and repeats are not chords")
    }

    private static func testBareFnHoldLifecycle() {
        let configuration = ShortcutConfiguration(hold: .defaultHold, toggle: .disabled)
        let down = ShortcutMatcher.reduce(
            state: ShortcutInputState(),
            event: .modifierChanged(keyCode: 63, isDown: true),
            configuration: configuration
        )
        let up = ShortcutMatcher.reduce(
            state: down.state,
            event: .modifierChanged(keyCode: 63, isDown: false),
            configuration: configuration
        )

        TestSupport.expectEqual(down.emittedEvents, [.holdActivated])
        TestSupport.expectEqual(down.consumeDecision, .consume)
        TestSupport.expectEqual(up.emittedEvents, [.holdDeactivated])
        TestSupport.expectEqual(up.consumeDecision, .consume)
    }

    private static func testDefaultShortcutSpecificityOrdering() {
        let configuration = ShortcutConfiguration(
            hold: .defaultHold,
            toggle: .defaultToggle
        )
        let commandDown = ShortcutMatcher.reduce(
            state: ShortcutInputState(),
            event: .modifierChanged(keyCode: 55, isDown: true),
            configuration: configuration
        )
        let fnDown = ShortcutMatcher.reduce(
            state: commandDown.state,
            event: .modifierChanged(keyCode: 63, isDown: true),
            configuration: configuration
        )
        let fnUp = ShortcutMatcher.reduce(
            state: fnDown.state,
            event: .modifierChanged(keyCode: 63, isDown: false),
            configuration: configuration
        )

        TestSupport.expectEqual(fnDown.emittedEvents, [.toggleActivated, .holdActivated])
        TestSupport.expectEqual(fnUp.emittedEvents, [.holdDeactivated, .toggleDeactivated])
    }

    private static func testRightOptionPresetIsSideSpecific() {
        let configuration = ShortcutConfiguration(
            hold: ShortcutPreset.rightOption.binding,
            toggle: .disabled
        )
        let leftOption = ShortcutMatcher.reduce(
            state: ShortcutInputState(),
            event: .modifierChanged(keyCode: 58, isDown: true),
            configuration: configuration
        )
        let rightOption = ShortcutMatcher.reduce(
            state: ShortcutInputState(),
            event: .modifierChanged(keyCode: 61, isDown: true),
            configuration: configuration
        )

        TestSupport.expectEqual(leftOption.emittedEvents, [])
        TestSupport.expectEqual(rightOption.emittedEvents, [.holdActivated])
    }

    private static func testExactModifierMatching() {
        TestSupport.expect(
            ShortcutBinding.exactModifierKeyCodesMatch([54], exactModifierKeyCodes: [54, 55]),
            "A generic Command binding should accept Right Command"
        )
        TestSupport.expect(
            ShortcutBinding.exactModifierKeyCodesMatch([55], exactModifierKeyCodes: [54, 55]),
            "A generic Command binding should accept Left Command"
        )
        TestSupport.expect(
            !ShortcutBinding.exactModifierKeyCodesMatch([55, 56], exactModifierKeyCodes: [55]),
            "Unexpected Shift should invalidate an exact Command binding"
        )
        TestSupport.expect(
            ShortcutBinding.exactModifierKeyCodesMatch(
                [55, 56],
                exactModifierKeyCodes: [55],
                permittedAdditionalExactMatchModifiers: [.shift]
            ),
            "Explicitly permitted Shift should not invalidate an exact Command binding"
        )
    }

    private static func testReducerHonorsExactModifierMatching() {
        let binding = ShortcutBinding(
            keyCode: 96,
            keyDisplay: "F5",
            modifiers: [.command],
            kind: .key,
            preset: nil,
            exactModifierKeyCodes: [55]
        )

        let rightCommandState = ShortcutMatcher.reduce(
            state: ShortcutInputState(),
            event: .modifierChanged(keyCode: 54, isDown: true),
            configuration: ShortcutConfiguration(hold: binding, toggle: .disabled)
        ).state
        let rightCommandKey = ShortcutMatcher.reduce(
            state: rightCommandState,
            event: .keyChanged(keyCode: 96, isDown: true, isRepeat: false),
            configuration: ShortcutConfiguration(hold: binding, toggle: .disabled)
        )
        TestSupport.expectEqual(rightCommandKey.emittedEvents, [])

        let leftCommandState = ShortcutMatcher.reduce(
            state: ShortcutInputState(),
            event: .modifierChanged(keyCode: 55, isDown: true),
            configuration: ShortcutConfiguration(hold: binding, toggle: .disabled)
        ).state
        let leftCommandKey = ShortcutMatcher.reduce(
            state: leftCommandState,
            event: .keyChanged(keyCode: 96, isDown: true, isRepeat: false),
            configuration: ShortcutConfiguration(hold: binding, toggle: .disabled)
        )
        TestSupport.expectEqual(leftCommandKey.emittedEvents, [.holdActivated])

        let shiftedState = ShortcutMatcher.reduce(
            state: leftCommandState,
            event: .modifierChanged(keyCode: 56, isDown: true),
            configuration: ShortcutConfiguration(hold: binding, toggle: .disabled)
        ).state
        let shiftedKey = ShortcutMatcher.reduce(
            state: shiftedState,
            event: .keyChanged(keyCode: 96, isDown: true, isRepeat: false),
            configuration: ShortcutConfiguration(hold: binding, toggle: .disabled)
        )
        TestSupport.expectEqual(shiftedKey.emittedEvents, [])

        let permittedConfiguration = ShortcutConfiguration(
            hold: binding,
            toggle: .disabled,
            permittedAdditionalExactMatchModifiers: [.shift]
        )
        let permittedKey = ShortcutMatcher.reduce(
            state: shiftedState,
            event: .keyChanged(keyCode: 96, isDown: true, isRepeat: false),
            configuration: permittedConfiguration
        )
        TestSupport.expectEqual(permittedKey.emittedEvents, [.holdActivated])
    }

    private static func testRepeatedKeyDownDoesNotReactivate() {
        let binding = ShortcutBinding(
            keyCode: 96,
            keyDisplay: "F5",
            modifiers: [],
            kind: .key,
            preset: nil
        )
        let configuration = ShortcutConfiguration(hold: binding, toggle: .disabled)
        let first = ShortcutMatcher.reduce(
            state: ShortcutInputState(),
            event: .keyChanged(keyCode: 96, isDown: true, isRepeat: false),
            configuration: configuration
        )
        let repeated = ShortcutMatcher.reduce(
            state: first.state,
            event: .keyChanged(keyCode: 96, isDown: true, isRepeat: true),
            configuration: configuration
        )

        TestSupport.expectEqual(first.emittedEvents, [.holdActivated])
        TestSupport.expectEqual(repeated.emittedEvents, [])
        TestSupport.expectEqual(repeated.state, first.state)
        TestSupport.expectEqual(repeated.consumeDecision, .consume)
    }

    private static func testPasteAgainFiresOnLeadingEdgeOnly() {
        let binding = ShortcutBinding(
            keyCode: 96,
            keyDisplay: "F5",
            modifiers: [],
            kind: .key,
            preset: nil
        )
        let configuration = ShortcutConfiguration(hold: .disabled, toggle: .disabled, copyAgain: binding)
        let firstDown = ShortcutMatcher.reduce(
            state: ShortcutInputState(),
            event: .keyChanged(keyCode: 96, isDown: true, isRepeat: false),
            configuration: configuration
        )
        let repeated = ShortcutMatcher.reduce(
            state: firstDown.state,
            event: .keyChanged(keyCode: 96, isDown: true, isRepeat: true),
            configuration: configuration
        )
        let up = ShortcutMatcher.reduce(
            state: repeated.state,
            event: .keyChanged(keyCode: 96, isDown: false, isRepeat: false),
            configuration: configuration
        )
        let secondDown = ShortcutMatcher.reduce(
            state: up.state,
            event: .keyChanged(keyCode: 96, isDown: true, isRepeat: false),
            configuration: configuration
        )

        TestSupport.expectEqual(firstDown.emittedEvents, [.copyAgainTriggered])
        TestSupport.expectEqual(repeated.emittedEvents, [])
        TestSupport.expectEqual(up.emittedEvents, [])
        TestSupport.expectEqual(secondDown.emittedEvents, [.copyAgainTriggered])
    }

    private static func testBackendResetClearsActiveBindings() {
        let configuration = ShortcutConfiguration(hold: .defaultHold, toggle: .defaultToggle)
        let commandDown = ShortcutMatcher.reduce(
            state: ShortcutInputState(),
            event: .modifierChanged(keyCode: 55, isDown: true),
            configuration: configuration
        )
        let fnDown = ShortcutMatcher.reduce(
            state: commandDown.state,
            event: .modifierChanged(keyCode: 63, isDown: true),
            configuration: configuration
        )
        let reset = ShortcutMatcher.reduce(
            state: fnDown.state,
            event: .backendReset,
            configuration: configuration
        )

        TestSupport.expectEqual(reset.emittedEvents, [.holdDeactivated, .toggleDeactivated])
        TestSupport.expectEqual(reset.consumeDecision, .passthrough)
        TestSupport.expect(reset.state.pressedKeyCodes.isEmpty, "Backend reset should clear pressed keys")
        TestSupport.expect(reset.state.pressedModifierKeyCodes.isEmpty, "Backend reset should clear modifiers")
        TestSupport.expect(!reset.state.holdIsActive && !reset.state.toggleIsActive, "Backend reset should clear active bindings")
    }

    private static func testBindingMigrationAndIdentity() {
        let stored = ShortcutBinding(
            keyCode: 96,
            keyDisplay: "F5",
            modifiers: [],
            kind: .key,
            preset: nil,
            exactModifierKeyCodes: [999, 61]
        )
        let normalized = stored.normalizedForStorageMigration()
        TestSupport.expectEqual(normalized.exactModifierKeyCodes, [61])
        TestSupport.expectEqual(normalized.modifiers, [.option])

        let first = ShortcutBinding(
            keyCode: 96,
            keyDisplay: "F5",
            modifiers: [.command, .option],
            kind: .key,
            preset: nil,
            exactModifierKeyCodes: [55, 58]
        )
        let second = ShortcutBinding(
            keyCode: 96,
            keyDisplay: "F5",
            modifiers: [.option, .command],
            kind: .key,
            preset: nil,
            exactModifierKeyCodes: [58, 55]
        )
        TestSupport.expectEqual(first.id, second.id)
    }

    private static func testConflictDetection() {
        let first = ShortcutBinding(
            keyCode: 96,
            keyDisplay: "F5",
            modifiers: [.command],
            kind: .key,
            preset: nil
        )
        let same = ShortcutBinding(
            keyCode: 96,
            keyDisplay: "F5",
            modifiers: [.command],
            kind: .key,
            preset: nil
        )
        let different = ShortcutBinding(
            keyCode: 97,
            keyDisplay: "F6",
            modifiers: [.command],
            kind: .key,
            preset: nil
        )

        TestSupport.expect(first.conflicts(with: same), "Equivalent bindings should conflict")
        TestSupport.expect(same.conflicts(with: first), "Conflict detection should be symmetric")
        TestSupport.expect(!first.conflicts(with: different), "Different primary keys should not conflict")
        TestSupport.expect(!first.conflicts(with: .disabled), "Disabled bindings should not conflict")
    }

    private static func testHoldSessionControllerLifecycle() {
        let controller = DictationShortcutSessionController()
        TestSupport.expectEqual(controller.handle(event: .holdActivated, isTranscribing: true), nil)
        TestSupport.expectEqual(controller.handle(event: .holdActivated, isTranscribing: false), .start(.hold))
        TestSupport.expectEqual(controller.handle(event: .holdDeactivated, isTranscribing: false), .stop)
        TestSupport.expectEqual(controller.activeMode, nil)
    }

    private static func testToggleSessionControllerLifecycle() {
        let controller = DictationShortcutSessionController()
        TestSupport.expectEqual(controller.handle(event: .toggleActivated, isTranscribing: false), .start(.toggle))
        TestSupport.expectEqual(controller.handle(event: .toggleActivated, isTranscribing: false), nil)
        TestSupport.expectEqual(controller.handle(event: .toggleDeactivated, isTranscribing: false), nil)
        TestSupport.expectEqual(controller.toggleStopArmed, true)
        TestSupport.expectEqual(controller.handle(event: .toggleActivated, isTranscribing: false), .stop)
        TestSupport.expectEqual(controller.activeMode, nil)
    }

    private static func testHoldToToggleSessionControllerLifecycle() {
        let controller = DictationShortcutSessionController()
        TestSupport.expectEqual(controller.handle(event: .holdActivated, isTranscribing: false), .start(.hold))
        TestSupport.expectEqual(controller.handle(event: .toggleActivated, isTranscribing: false), .switchedToToggle)
        TestSupport.expectEqual(controller.handle(event: .holdDeactivated, isTranscribing: false), nil)
        TestSupport.expectEqual(controller.activeMode, .toggle)
        TestSupport.expectEqual(controller.handle(event: .copyAgainTriggered, isTranscribing: false), nil)
        controller.beginManual(mode: .hold)
        TestSupport.expectEqual(controller.activeMode, .hold)
        controller.forceToggleMode()
        TestSupport.expectEqual(controller.activeMode, .toggle)
        controller.reset()
        TestSupport.expectEqual(controller.activeMode, nil)
        TestSupport.expectEqual(controller.toggleStopArmed, false)
    }

    // MARK: Space latch (hold, then Space: hands-free)

    private static let space: UInt16 = 49
    private static let fn: UInt16 = 63

    /// Feeds input events through the matcher and the session controller the
    /// way HotkeyManager and AppState do: the matcher is told whether a hold
    /// dictation is in progress, and every emitted event goes to the controller.
    private final class LatchHarness {
        let configuration: ShortcutConfiguration
        let controller = DictationShortcutSessionController()
        var state = ShortcutInputState()
        /// AppState lets a new dictation start while earlier ones transcribe,
        /// so this stays false: the controller itself must keep the rest of a
        /// finishing chord from starting a new dictation.
        var isTranscribing = false

        init(configuration: ShortcutConfiguration) {
            self.configuration = configuration
        }

        @discardableResult
        func send(_ event: ShortcutInputEvent) -> (result: ShortcutMatchResult, actions: [DictationShortcutAction]) {
            let result = ShortcutMatcher.reduce(
                state: state,
                event: event,
                configuration: configuration,
                holdSessionIsActive: controller.acceptsLatch
            )
            state = result.state
            var actions: [DictationShortcutAction] = []
            for emitted in result.emittedEvents {
                guard let action = controller.handle(event: emitted, isTranscribing: isTranscribing) else { continue }
                actions.append(action)
            }
            return (result, actions)
        }

        @discardableResult
        func spaceDown(repeat isRepeat: Bool = false) -> (result: ShortcutMatchResult, actions: [DictationShortcutAction]) {
            send(.keyChanged(keyCode: ShortcutCoreTests.space, isDown: true, isRepeat: isRepeat))
        }

        @discardableResult
        func spaceUp() -> (result: ShortcutMatchResult, actions: [DictationShortcutAction]) {
            send(.keyChanged(keyCode: ShortcutCoreTests.space, isDown: false, isRepeat: false))
        }
    }

    private static func defaultHarness() -> LatchHarness {
        LatchHarness(configuration: ShortcutConfiguration(hold: .defaultHold, toggle: .defaultToggle))
    }

    private static func testSpaceLatchesHoldIntoHandsFree() {
        let harness = defaultHarness()
        TestSupport.expectEqual(harness.send(.modifierChanged(keyCode: fn, isDown: true)).actions, [.start(.hold)])

        let down = harness.spaceDown()
        TestSupport.expectEqual(down.result.emittedEvents, [.latchActivated])
        TestSupport.expectEqual(down.result.consumeDecision, .consume)
        TestSupport.expectEqual(down.actions, [.switchedToToggle])
        TestSupport.expectEqual(harness.controller.activeMode, .toggle)

        let up = harness.spaceUp()
        TestSupport.expectEqual(up.result.emittedEvents, [])
        TestSupport.expectEqual(up.result.consumeDecision, .consume)
        TestSupport.expect(!harness.state.latchKeyIsDown, "Latch Space key-up should clear the swallowed key")
    }

    private static func testLatchedHoldKeyReleaseDoesNotStopAndNextPressStops() {
        let harness = defaultHarness()
        harness.send(.modifierChanged(keyCode: fn, isDown: true))
        harness.spaceDown()
        harness.spaceUp()

        TestSupport.expectEqual(harness.send(.modifierChanged(keyCode: fn, isDown: false)).actions, [])
        TestSupport.expectEqual(harness.controller.activeMode, .toggle)
        TestSupport.expectEqual(harness.controller.holdStopArmed, true)

        TestSupport.expectEqual(harness.send(.modifierChanged(keyCode: fn, isDown: true)).actions, [.stop])
        TestSupport.expectEqual(harness.controller.activeMode, nil)
        harness.isTranscribing = false
        // Letting go after finishing starts nothing.
        TestSupport.expectEqual(harness.send(.modifierChanged(keyCode: fn, isDown: false)).actions, [])
        TestSupport.expectEqual(harness.controller.activeMode, nil)
    }

    private static func testSpaceWithoutHoldIsIgnoredAndNotSwallowed() {
        let harness = defaultHarness()
        let down = harness.spaceDown()
        TestSupport.expectEqual(down.result.emittedEvents, [])
        TestSupport.expectEqual(down.result.consumeDecision, .passthrough)
        TestSupport.expectEqual(harness.spaceDown(repeat: true).result.consumeDecision, .passthrough)
        TestSupport.expectEqual(harness.spaceUp().result.consumeDecision, .passthrough)
        TestSupport.expectEqual(harness.controller.activeMode, nil)
    }

    private static func testSpaceDuringHandsFreeIsIgnoredAndNotSwallowed() {
        let harness = defaultHarness()
        harness.send(.modifierChanged(keyCode: fn, isDown: true))
        harness.spaceDown()
        harness.spaceUp()
        harness.send(.modifierChanged(keyCode: fn, isDown: false))
        TestSupport.expectEqual(harness.controller.activeMode, .toggle)

        // Typing elsewhere while hands-free: every Space reaches the app.
        for _ in 0..<2 {
            let down = harness.spaceDown()
            TestSupport.expectEqual(down.result.emittedEvents, [])
            TestSupport.expectEqual(down.result.consumeDecision, .passthrough)
            TestSupport.expectEqual(harness.spaceUp().result.consumeDecision, .passthrough)
        }
        TestSupport.expectEqual(harness.controller.activeMode, .toggle)

        // Even with the hold key down again (which finishes), Space is not taken.
        harness.send(.modifierChanged(keyCode: fn, isDown: true))
        TestSupport.expectEqual(harness.spaceDown().result.consumeDecision, .passthrough)
    }

    private static func testSpaceWithHoldKeyButNoDictationIsNotSwallowed() {
        // Hold key down while a previous dictation is transcribing: no session.
        let configuration = ShortcutConfiguration(hold: .defaultHold, toggle: .defaultToggle)
        let fnDown = ShortcutMatcher.reduce(
            state: ShortcutInputState(),
            event: .modifierChanged(keyCode: fn, isDown: true),
            configuration: configuration
        )
        TestSupport.expect(fnDown.state.holdIsActive, "fn should activate hold")
        let spaceDown = ShortcutMatcher.reduce(
            state: fnDown.state,
            event: .keyChanged(keyCode: space, isDown: true, isRepeat: false),
            configuration: configuration,
            holdSessionIsActive: false
        )
        TestSupport.expectEqual(spaceDown.emittedEvents, [])
        TestSupport.expectEqual(spaceDown.consumeDecision, .passthrough)
    }

    private static func testLatchSpaceRepeatsAreSwallowedButChangeNothing() {
        let harness = defaultHarness()
        harness.send(.modifierChanged(keyCode: fn, isDown: true))
        TestSupport.expectEqual(harness.spaceDown().actions, [.switchedToToggle])

        for _ in 0..<5 {
            let repeated = harness.spaceDown(repeat: true)
            TestSupport.expectEqual(repeated.result.emittedEvents, [])
            TestSupport.expectEqual(repeated.result.consumeDecision, .consume)
            TestSupport.expectEqual(repeated.actions, [])
        }
        // Still swallowed after the hold key is let go, until Space comes up.
        harness.send(.modifierChanged(keyCode: fn, isDown: false))
        TestSupport.expectEqual(harness.spaceDown(repeat: true).result.consumeDecision, .consume)
        TestSupport.expectEqual(harness.spaceUp().result.consumeDecision, .consume)
        TestSupport.expectEqual(harness.controller.activeMode, .toggle)
        // The next Space is an ordinary one.
        TestSupport.expectEqual(harness.spaceDown().result.consumeDecision, .passthrough)
    }

    private static func testLatchWorksWithNonFnHoldKey() {
        // Right Option (a modifier) and F5 (an ordinary key) as the dictation key.
        let rightOption = LatchHarness(configuration: ShortcutConfiguration(
            hold: ShortcutPreset.rightOption.binding,
            toggle: .disabled
        ))
        TestSupport.expectEqual(rightOption.send(.modifierChanged(keyCode: 61, isDown: true)).actions, [.start(.hold)])
        let optionLatch = rightOption.spaceDown()
        TestSupport.expectEqual(optionLatch.actions, [.switchedToToggle])
        TestSupport.expectEqual(optionLatch.result.consumeDecision, .consume)
        TestSupport.expectEqual(rightOption.spaceUp().result.consumeDecision, .consume)
        TestSupport.expectEqual(rightOption.send(.modifierChanged(keyCode: 61, isDown: false)).actions, [])
        TestSupport.expectEqual(rightOption.send(.modifierChanged(keyCode: 61, isDown: true)).actions, [.stop])

        let f5 = LatchHarness(configuration: ShortcutConfiguration(hold: ShortcutPreset.f5.binding, toggle: .disabled))
        TestSupport.expectEqual(f5.send(.keyChanged(keyCode: 96, isDown: true, isRepeat: false)).actions, [.start(.hold)])
        let f5Latch = f5.spaceDown()
        TestSupport.expectEqual(f5Latch.actions, [.switchedToToggle])
        TestSupport.expectEqual(f5Latch.result.consumeDecision, .consume)
        TestSupport.expectEqual(f5.send(.keyChanged(keyCode: 96, isDown: true, isRepeat: true)).actions, [])
        TestSupport.expectEqual(f5.spaceUp().result.consumeDecision, .consume)
        TestSupport.expectEqual(f5.send(.keyChanged(keyCode: 96, isDown: false, isRepeat: false)).actions, [])
        TestSupport.expectEqual(f5.send(.keyChanged(keyCode: 96, isDown: true, isRepeat: false)).actions, [.stop])
    }

    private static func testSpaceAsDictationKeyNeverLatches() {
        let spaceHold = ShortcutBinding(keyCode: space, keyDisplay: "Space", modifiers: [.control], kind: .key, preset: nil)
        let harness = LatchHarness(configuration: ShortcutConfiguration(hold: spaceHold, toggle: .disabled))
        harness.send(.modifierChanged(keyCode: 59, isDown: true))
        let down = harness.spaceDown()
        TestSupport.expectEqual(down.actions, [.start(.hold)])
        TestSupport.expect(!down.result.emittedEvents.contains(.latchActivated), "Space as the dictation key must not latch")
        TestSupport.expectEqual(harness.spaceDown(repeat: true).actions, [])
        TestSupport.expectEqual(harness.controller.activeMode, .hold)
        TestSupport.expectEqual(harness.spaceUp().actions, [.stop])
    }

    private static func testBackendResetClearsLatchKey() {
        let harness = defaultHarness()
        harness.send(.modifierChanged(keyCode: fn, isDown: true))
        harness.spaceDown()
        TestSupport.expect(harness.state.latchKeyIsDown, "Latch should remember the swallowed Space")
        harness.send(.backendReset)
        TestSupport.expect(!harness.state.latchKeyIsDown, "Backend reset should forget the swallowed Space")
        TestSupport.expectEqual(harness.controller.activeMode, .toggle)
        TestSupport.expectEqual(harness.controller.holdStopArmed, true)
    }

    private static func testLatchedSessionStillEndsWithToggleShortcut() {
        // Command then fn: the toggle shortcut finishes a latched dictation.
        let harness = defaultHarness()
        harness.send(.modifierChanged(keyCode: fn, isDown: true))
        harness.spaceDown()
        harness.spaceUp()
        harness.send(.modifierChanged(keyCode: fn, isDown: false))
        harness.send(.modifierChanged(keyCode: 55, isDown: true))
        TestSupport.expectEqual(harness.send(.modifierChanged(keyCode: fn, isDown: true)).actions, [.stop])
        TestSupport.expectEqual(harness.controller.activeMode, nil)
    }

    private static func testToggleChordReleaseDoesNotEndHandsFree() {
        // Toggle shortcut fn + Command, let go in either order: fn is briefly
        // held alone, which must not count as the finishing press.
        for commandFirst in [true, false] {
            let harness = defaultHarness()
            harness.send(.modifierChanged(keyCode: fn, isDown: true))
            TestSupport.expectEqual(harness.send(.modifierChanged(keyCode: 55, isDown: true)).actions, [.switchedToToggle])
            if commandFirst {
                TestSupport.expectEqual(harness.send(.modifierChanged(keyCode: 55, isDown: false)).actions, [])
                TestSupport.expectEqual(harness.send(.modifierChanged(keyCode: fn, isDown: false)).actions, [])
            } else {
                TestSupport.expectEqual(harness.send(.modifierChanged(keyCode: fn, isDown: false)).actions, [])
                TestSupport.expectEqual(harness.send(.modifierChanged(keyCode: 55, isDown: false)).actions, [])
            }
            TestSupport.expectEqual(harness.controller.activeMode, .toggle)
            TestSupport.expectEqual(harness.send(.modifierChanged(keyCode: fn, isDown: true)).actions, [.stop])
        }

        // Started with Command first: fn joins the chord, then the same rule.
        let harness = defaultHarness()
        harness.send(.modifierChanged(keyCode: 55, isDown: true))
        TestSupport.expectEqual(harness.send(.modifierChanged(keyCode: fn, isDown: true)).actions, [.start(.toggle)])
        TestSupport.expectEqual(harness.send(.modifierChanged(keyCode: 55, isDown: false)).actions, [])
        TestSupport.expectEqual(harness.send(.modifierChanged(keyCode: fn, isDown: false)).actions, [])
        TestSupport.expectEqual(harness.controller.activeMode, .toggle)
        TestSupport.expectEqual(harness.send(.modifierChanged(keyCode: fn, isDown: true)).actions, [.stop])
    }

    private static func testPillStartedHandsFreeEndsWithHoldKey() {
        let harness = defaultHarness()
        harness.controller.beginManual(mode: .toggle)
        TestSupport.expectEqual(harness.controller.holdStopArmed, true)
        TestSupport.expectEqual(harness.spaceDown().result.consumeDecision, .passthrough)
        harness.spaceUp()
        TestSupport.expectEqual(harness.send(.modifierChanged(keyCode: fn, isDown: true)).actions, [.stop])
    }

    private static func testPillStartedHandsFreeEndsWithOneTogglePress() {
        // A toggle shortcut that does not contain the hold key (here F5 as
        // toggle): after a pill click its first press finishes. It used to
        // take two, because a manual start left the toggle stop unarmed.
        let controller = DictationShortcutSessionController()
        controller.beginManual(mode: .toggle)
        TestSupport.expectEqual(controller.toggleStopArmed, true)
        TestSupport.expectEqual(controller.handle(event: .toggleActivated, isTranscribing: false), .stop)
        // Still held when hands-free begins (the shortcut started it): the
        // release arms it, the next press finishes.
        let held = DictationShortcutSessionController()
        _ = held.handle(event: .toggleActivated, isTranscribing: false)
        held.reset()
        held.beginManual(mode: .toggle)
        TestSupport.expectEqual(held.toggleStopArmed, false)
        TestSupport.expectEqual(held.handle(event: .toggleDeactivated, isTranscribing: false), nil)
        TestSupport.expectEqual(held.handle(event: .toggleActivated, isTranscribing: false), .stop)
    }

    private static func testDeferredResetSparesANewerSession() {
        // fn let go and pressed again within one run-loop turn: the controller
        // ends session 1 and starts session 2 before AppState acts on either.
        let controller = DictationShortcutSessionController()
        TestSupport.expectEqual(controller.handle(event: .holdActivated, isTranscribing: false), .start(.hold))
        let first = controller.session
        TestSupport.expectEqual(controller.handle(event: .holdDeactivated, isTranscribing: false), .stop)
        TestSupport.expectEqual(controller.handle(event: .holdActivated, isTranscribing: false), .start(.hold))
        let second = controller.session
        TestSupport.expect(second != first, "a new session number")
        // The deferred stop of session 1 resets "its" session: session 2 must survive.
        controller.reset(ifSession: first)
        TestSupport.expect(controller.isCurrent(second), "the newer session is untouched")
        TestSupport.expectEqual(controller.activeMode, .hold)
        TestSupport.expectEqual(controller.handle(event: .holdDeactivated, isTranscribing: false), .stop)
        TestSupport.expect(!controller.isCurrent(second), "and ends with its own release")
        // A manual start is a session too.
        let manual = controller.beginManual(mode: .toggle)
        TestSupport.expect(controller.isCurrent(manual), "pill click session")
        controller.reset(ifSession: manual)
        TestSupport.expectEqual(controller.activeMode, nil)
    }
}
