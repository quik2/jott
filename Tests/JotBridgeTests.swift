import Foundation

/// The pure halves of the Jott window adapters (Sources/JotBridge/JotBridgeCore.swift)
/// and the engine's stock-hallucination rule. Synthetic data only.
enum JotBridgeTests {
    static func run() {
        levelMeterPlan()
        testHistoryMapping()
        testRetryableRows()
        testOriginalText()
        testPasteLastShortcut()
        testRetentionMapping()
        testVocabulary()
        testShortcutFromBinding()
        testShortcutToBinding()
        testShortcutRoundTrips()
        testShortcutRejections()
        testEngineStatus()
        testCredits()
        testHallucinationFilter()
        testInstallLocation()
    }

    // MARK: Install location

    private static func testInstallLocation() {
        TestSupport.expect(JotInstallLocation.runsFromDiskImage(bundlePath: "/Volumes/Jott 1.0/Jott.app", volumeIsReadOnly: true),
                           "the disk image")
        TestSupport.expect(JotInstallLocation.runsFromDiskImage(
            bundlePath: "/private/var/folders/x/AppTranslocation/1234/d/Jott.app", volumeIsReadOnly: false), "translocated")
        TestSupport.expect(!JotInstallLocation.runsFromDiskImage(bundlePath: "/Applications/Jott.app", volumeIsReadOnly: false),
                           "Applications")
        TestSupport.expect(!JotInstallLocation.runsFromDiskImage(bundlePath: "/Volumes/External/Jott.app", volumeIsReadOnly: false),
                           "a writable external drive")
    }

    // MARK: History

    private static func item(
        _ seconds: TimeInterval, raw: String, cleaned: String, status: String = "Pasted",
        timings: String = "", app: DictationTargetApp? = nil
    ) -> PipelineHistoryItem {
        PipelineHistoryItem(
            timestamp: Date(timeIntervalSince1970: seconds), rawTranscript: raw, cleanedTranscript: cleaned,
            status: status, timings: timings, customVocabulary: "", targetApp: app)
    }

    private static func testHistoryMapping() {
        let app = DictationTargetApp(name: "Notes", bundleIdentifier: "com.example.notes")
        let older = item(100, raw: "hello  world", cleaned: "Hello world.",
                         timings: "audio 2.50 s · model wait 0 ms", app: app)
        let newer = item(200, raw: "raw only text", cleaned: "  ")
        let failed = item(300, raw: "", cleaned: "", status: "Error: model missing")
        let silent = item(400, raw: " ", cleaned: "")

        let entries = JotHistoryMapping.entries(from: [older, failed, newer, silent])
        TestSupport.expectEqual(entries.map(\.id), [newer.id, older.id])

        let first = entries[1]
        TestSupport.expectEqual(first.text, "Hello world.")
        TestSupport.expectEqual(first.date, Date(timeIntervalSince1970: 100))
        TestSupport.expectEqual(first.appName, "Notes")
        TestSupport.expectEqual(first.appBundleID, "com.example.notes")
        TestSupport.expectEqual(first.audioSeconds, 2.5)
        TestSupport.expectEqual(first.words, 2)

        // Nothing pasted: Whisper's text; no app, no length.
        TestSupport.expectEqual(entries[0].text, "raw only text")
        TestSupport.expectEqual(entries[0].appName, nil)
        TestSupport.expectEqual(entries[0].audioSeconds, nil)
        TestSupport.expectEqual(entries[0].words, 3)
    }

    /// Empty and failed runs of at least 3 s show (to be retried); the new
    /// entry fields map from the stored row.
    private static func testRetryableRows() {
        let kept = "kept.wav", gone = "gone.wav"
        func row(_ status: String, seconds: String?, file: String?) -> PipelineHistoryItem {
            PipelineHistoryItem(timestamp: Date(timeIntervalSince1970: 500), rawTranscript: "", cleanedTranscript: "",
                                status: status, timings: seconds.map { "audio \($0) s · model wait 0 ms" } ?? "",
                                customVocabulary: "", audioFileName: file,
                                targetApp: DictationTargetApp(name: "Notes", bundleIdentifier: "com.example.notes"))
        }
        let exists: (String) -> Bool = { $0 == kept }

        let silent = JotHistoryMapping.entry(from: row("Nothing heard", seconds: "6.40", file: kept), audioExists: exists)
        TestSupport.expectEqual(silent?.status, .nothingHeard)
        TestSupport.expectEqual(silent?.canRetry, true)
        TestSupport.expectEqual(silent?.text, "")
        TestSupport.expectEqual(silent?.words, 0)
        TestSupport.expectEqual(silent?.audioSeconds, 6.4)
        TestSupport.expectEqual(silent?.appName, "Notes")

        let failed = JotHistoryMapping.entry(from: row("Error: model missing", seconds: "3.00", file: kept), audioExists: exists)
        TestSupport.expectEqual(failed?.status, .failed)
        TestSupport.expectEqual(failed?.canRetry, true)

        // Retention deleted the recording: shown, but no Retry.
        let noAudio = JotHistoryMapping.entry(from: row("Nothing heard", seconds: "5.00", file: gone), audioExists: exists)
        TestSupport.expectEqual(noAudio?.status, .nothingHeard)
        TestSupport.expectEqual(noAudio?.canRetry, false)
        TestSupport.expectEqual(JotHistoryMapping.entry(from: row("Nothing heard", seconds: "5.00", file: nil))?.canRetry, false)

        // Shorter than 3 s, or of unknown length (older failed rows): hidden as before.
        TestSupport.expect(JotHistoryMapping.entry(from: row("Nothing heard", seconds: "2.99", file: kept), audioExists: exists) == nil,
                           "A short empty run stays hidden")
        TestSupport.expect(JotHistoryMapping.entry(from: row("Error: x", seconds: nil, file: kept), audioExists: exists) == nil,
                           "No length, no row")
        // "press enter" on its own did what it was asked: not a failure.
        TestSupport.expect(JotHistoryMapping.entry(from: row("Nothing heard; detected press enter command", seconds: "4.00",
                                                             file: kept), audioExists: exists) == nil,
                           "A bare press-enter command is not shown")

        // Retry of a "Nothing heard" row decodes without the voice gate.
        TestSupport.expect(!JotHistoryMapping.retryUsesVoiceDetection(for: .nothingHeard), "Nothing heard: no VAD")
        TestSupport.expect(JotHistoryMapping.retryUsesVoiceDetection(for: .failed), "Failed: as before")

        // Ordering keeps empty rows in place by time.
        let text = PipelineHistoryItem(timestamp: Date(timeIntervalSince1970: 400), rawTranscript: "hi", cleanedTranscript: "Hi.",
                                       status: "Pasted", timings: "", customVocabulary: "")
        let entries = JotHistoryMapping.entries(from: [text, row("Nothing heard", seconds: "4.00", file: kept)], audioExists: exists)
        TestSupport.expectEqual(entries.map(\.status), [.nothingHeard, .normal])

        // Normal rows: status normal, and whether their audio is still there.
        let normal = JotHistoryMapping.entry(from: PipelineHistoryItem(
            timestamp: Date(), rawTranscript: "x", cleanedTranscript: "X.", status: "Pasted", timings: "",
            customVocabulary: "", audioFileName: kept), audioExists: exists)
        TestSupport.expectEqual(normal?.status, .normal)
        TestSupport.expectEqual(normal?.canRetry, true)
    }

    /// The raw transcript rides along; "Original" shows only when it differs
    /// from the shown text after trimming.
    private static func testOriginalText() {
        let filler = item(1, raw: "Um, so the meeting is at three.", cleaned: "So the meeting is at three.")
        let entry = JotHistoryMapping.entry(from: filler)
        TestSupport.expectEqual(entry?.rawText, "Um, so the meeting is at three.")
        TestSupport.expectEqual(entry?.originalToShow, "Um, so the meeting is at three.")

        let same = JotHistoryMapping.entry(from: item(2, raw: "  Hello there.\n", cleaned: "Hello there."))
        TestSupport.expectEqual(same?.originalToShow, nil)
        // Nothing pasted: the shown text is Whisper's, so there is nothing more.
        let rawOnly = JotHistoryMapping.entry(from: item(3, raw: "raw only", cleaned: ""))
        TestSupport.expectEqual(rawOnly?.text, "raw only")
        TestSupport.expectEqual(rawOnly?.originalToShow, nil)
        TestSupport.expectEqual(DictationEntry(date: Date(), text: "A", rawText: "  ").originalToShow, nil)
        TestSupport.expectEqual(DictationEntry(date: Date(), text: "", rawText: "x", status: .nothingHeard).originalToShow, nil)
    }

    /// "Paste last dictation": keycaps or none, and the window's conflict wording.
    private static func testPasteLastShortcut() {
        TestSupport.expectEqual(JotShortcutConflict.pasteLastKeys(.disabled), nil)
        TestSupport.expectEqual(JotShortcutConflict.pasteLastKeys(ShortcutPreset.f5.binding), DictationShortcut(keys: ["F5"], isHold: false))

        let pasteLast = binding(["⌃", "⌥", "V"], hold: false)!
        TestSupport.expectEqual(JotShortcutConflict.pasteLast(pasteLast, hold: .defaultHold, toggle: .defaultToggle), nil)
        TestSupport.expectEqual(JotShortcutConflict.pasteLast(.defaultHold, hold: .defaultHold, toggle: .defaultToggle),
                                JotShortcutConflict.pasteLastIsDictationKey)
        TestSupport.expectEqual(JotShortcutConflict.pasteLast(.defaultToggle, hold: .defaultHold, toggle: .defaultToggle),
                                JotShortcutConflict.pasteLastIsHandsFree)
        // fn recorded on its own for paste-last is the dictation key.
        let fnAlone = binding(["fn"], hold: true)!
        TestSupport.expectEqual(JotShortcutConflict.pasteLast(fnAlone, hold: .defaultHold, toggle: .disabled),
                                JotShortcutConflict.pasteLastIsDictationKey)
        // The other way round: the dictation key may not take paste-last's keys.
        TestSupport.expectEqual(JotShortcutConflict.dictationKey(pasteLast, pasteLast: pasteLast),
                                JotShortcutConflict.dictationKeyIsPasteLast)
        TestSupport.expectEqual(JotShortcutConflict.dictationKey(.defaultHold, pasteLast: .disabled), nil)
    }

    // MARK: Retention

    private static func testRetentionMapping() {
        for retention in HistoryRetention.allCases {
            let keep = JotRetentionMapping.keep(from: retention)
            TestSupport.expectEqual(keep.rawValue, retention.rawValue)
            TestSupport.expectEqual(JotRetentionMapping.retention(from: keep), retention)
        }
        TestSupport.expectEqual(HistoryKeep.allCases.count, HistoryRetention.allCases.count)
    }

    // MARK: Dictionary

    private static func testVocabulary() {
        TestSupport.expectEqual(JotVocabulary.words(in: "Brindlewick, Jott;\n  whisper.cpp \n,,"), ["Brindlewick", "Jott", "whisper.cpp"])
        TestSupport.expectEqual(JotVocabulary.words(in: ""), [])

        var (vocabulary, result) = JotVocabulary.adding("  Zephyrine ", to: "")
        TestSupport.expectEqual(result, .added("Zephyrine"))
        TestSupport.expectEqual(vocabulary, "Zephyrine")

        (vocabulary, result) = JotVocabulary.adding("Ottoline", to: vocabulary)
        TestSupport.expectEqual(result, .added("Ottoline"))
        TestSupport.expectEqual(vocabulary, "Zephyrine,\nOttoline")

        (vocabulary, result) = JotVocabulary.adding("zephyrine", to: vocabulary)
        TestSupport.expectEqual(result, .duplicate("Zephyrine"))
        TestSupport.expectEqual(vocabulary, "Zephyrine,\nOttoline")

        TestSupport.expectEqual(JotVocabulary.adding(" \n ", to: vocabulary).result, .empty)
        // Separators inside one word must not split it into two terms.
        TestSupport.expectEqual(JotVocabulary.adding("Brannick, Esq", to: "").result, .added("Brannick Esq"))

        TestSupport.expectEqual(JotVocabulary.removing("Zephyrine", from: "Zephyrine,\nOttoline; Brannick"), "Ottoline, Brannick")
        TestSupport.expectEqual(JotVocabulary.removing("Nope", from: "A, B"), "A, B")
    }

    // MARK: Shortcut

    private static func testShortcutFromBinding() {
        TestSupport.expectEqual(JotShortcutConversion.shortcut(from: .defaultHold), DictationShortcut(keys: ["fn"], isHold: true))
        TestSupport.expectEqual(JotShortcutConversion.shortcut(from: ShortcutPreset.rightOption.binding),
                                DictationShortcut(keys: ["Right ⌥"], isHold: true))
        TestSupport.expectEqual(JotShortcutConversion.shortcut(from: ShortcutPreset.f5.binding),
                                DictationShortcut(keys: ["F5"], isHold: false))
        // fn + ⌘ held (the default tap-to-toggle binding), canonical order.
        TestSupport.expectEqual(JotShortcutConversion.shortcut(from: .defaultToggle),
                                DictationShortcut(keys: ["fn", "⌘"], isHold: true))
        TestSupport.expectEqual(JotShortcutConversion.shortcut(from: .disabled).keys, ["Off"])

        // A key binding as the old recorder stored it: exact left modifiers.
        let old = ShortcutBinding(keyCode: 49, keyDisplay: "Space", modifiers: [.control, .option],
                                  kind: .key, preset: nil, exactModifierKeyCodes: [59, 58])
        TestSupport.expectEqual(JotShortcutConversion.shortcut(from: old), DictationShortcut(keys: ["⌃", "⌥", "Space"], isHold: false))
        let rightCommand = ShortcutBinding(keyCode: 2, keyDisplay: "D", modifiers: [.command],
                                           kind: .key, preset: nil, exactModifierKeyCodes: [54])
        TestSupport.expectEqual(JotShortcutConversion.shortcut(from: rightCommand).keys, ["Right ⌘", "D"])
    }

    private static func binding(_ keys: [String], hold: Bool, layout: @escaping (String) -> UInt16? = { _ in nil }) -> ShortcutBinding? {
        if case .success(let binding) = JotShortcutConversion.binding(from: DictationShortcut(keys: keys, isHold: hold),
                                                                    keyCodeForCharacter: layout) {
            return binding
        }
        return nil
    }

    private static func error(_ keys: [String], hold: Bool) -> String? {
        if case .failure(let error) = JotShortcutConversion.binding(from: DictationShortcut(keys: keys, isHold: hold)) {
            return error.text
        }
        return nil
    }

    private static func testShortcutToBinding() {
        TestSupport.expectEqual(binding(["fn"], hold: true), ShortcutPreset.fnKey.binding)
        TestSupport.expectEqual(binding(["Right ⌥"], hold: true), ShortcutPreset.rightOption.binding)
        TestSupport.expectEqual(binding(["F5"], hold: false), ShortcutPreset.f5.binding)

        let rightCommand = binding(["Right ⌘"], hold: true)
        TestSupport.expectEqual(rightCommand?.kind, .modifierKey)
        TestSupport.expectEqual(rightCommand?.keyCode, 54)
        TestSupport.expectEqual(rightCommand?.exactModifierKeyCodes, [54])

        let controlOptionSpace = binding(["⌃", "⌥", "Space"], hold: false)
        TestSupport.expectEqual(controlOptionSpace?.kind, .key)
        TestSupport.expectEqual(controlOptionSpace?.keyCode, 49)
        TestSupport.expectEqual(controlOptionSpace?.modifiers, [.control, .option])
        // Either side of each modifier, and no other modifier.
        TestSupport.expectEqual(controlOptionSpace?.exactModifierKeyCodes, [59, 62, 58, 61])
        TestSupport.expectEqual(controlOptionSpace?.isCustom, true)

        // Letters: US position unless the current layout says otherwise.
        TestSupport.expectEqual(binding(["⌥", "D"], hold: false)?.keyCode, 2)
        TestSupport.expectEqual(binding(["⌥", "D"], hold: false)?.keyDisplay, "D")
        TestSupport.expectEqual(binding(["⌥", "A"], hold: false, layout: { $0 == "A" ? 12 : nil })?.keyCode, 12)
        TestSupport.expectEqual(binding(["⌘", "F12"], hold: false)?.keyCode, 111)
        TestSupport.expectEqual(binding(["F13"], hold: false)?.keyCode, 105)
    }

    private static func testShortcutRoundTrips() {
        let cases: [DictationShortcut] = [
            DictationShortcut(keys: ["fn"], isHold: true),
            DictationShortcut(keys: ["Right ⌥"], isHold: true),
            DictationShortcut(keys: ["Right ⌘"], isHold: true),
            DictationShortcut(keys: ["F5"], isHold: false),
            DictationShortcut(keys: ["⌃", "⌥", "Space"], isHold: false),
            DictationShortcut(keys: ["⇧", "⌘", "K"], isHold: false),
            DictationShortcut(keys: ["fn", "Return"], isHold: false),
        ]
        for shortcut in cases {
            guard let made = binding(shortcut.keys, hold: shortcut.isHold) else {
                fatalError("Expected \(shortcut.keys) to convert")
            }
            TestSupport.expectEqual(JotShortcutConversion.shortcut(from: made), shortcut)
            // And the binding survives the app's storage normalisation.
            TestSupport.expectEqual(made.normalizedForStorageMigration(), made)
        }
    }

    private static func testShortcutRejections() {
        TestSupport.expectEqual(error(["A"], hold: false), "A single letter would type itself. Add a modifier like ⌃ or ⌥.")
        TestSupport.expect(error(["Space"], hold: false) != nil, "bare Space must be rejected")
        TestSupport.expect(error(["⌘"], hold: true) != nil, "left Command alone must be rejected")
        TestSupport.expect(error(["⇧"], hold: true) != nil, "Shift alone must be rejected")
        TestSupport.expect(error(["⌃", "⌥"], hold: true) != nil, "two modifiers without a key must be rejected")
        TestSupport.expect(error([], hold: true) != nil, "empty must be rejected")
        TestSupport.expect(error(["⌘", "Esc"], hold: false) != nil, "unknown key name must be rejected")
    }

    // MARK: Engine status, About

    private static func testEngineStatus() {
        TestSupport.expectEqual(FlowPillEngineStatus(WhisperEngineState.loading), .loading)
        TestSupport.expectEqual(FlowPillEngineStatus(WhisperEngineState.ready), .ready)
        TestSupport.expectEqual(FlowPillEngineStatus(WhisperEngineState.failed("Reinstall Jott.")), .failed("Reinstall Jott."))
    }

    private static func testCredits() {
        TestSupport.expectEqual(JotCredits.versionString(short: "1.0.0", build: "3"), "1.0.0 (3)")
        TestSupport.expectEqual(JotCredits.versionString(short: "1.0.0", build: "1.0.0"), "1.0.0")
        TestSupport.expectEqual(JotCredits.modelName(fromFileName: "ggml-large-v3-turbo-q8_0.bin"), "large-v3-turbo")
        TestSupport.expectEqual(JotCredits.modelName(fromFileName: "ggml-base.en.bin"), "base.en")
        TestSupport.expectEqual(JotCredits.modelName(fromFileName: nil), nil)
        let credit = JotCredits.speechModelCredit(modelFileName: "ggml-large-v3-turbo-q8_0.bin")
        TestSupport.expect(credit.contains("Whisper large-v3-turbo") && credit.contains("whisper.cpp"), credit)
    }

    // MARK: Stock hallucinations

    private static func testHallucinationFilter() {
        typealias F = StockHallucinationFilter
        let drop = { (text: String, p: [Float]) in F.shouldDiscard(text: text, textTokenProbabilities: p) }

        // Measured inventions (bundled model, VAD on): unsure first token, certain rest.
        TestSupport.expect(drop("Thank you.", [0.093, 0.993, 0.924]), "220 Hz tone")
        TestSupport.expect(drop("Thank you.", [0.072, 0.995, 0.904]), "arpeggio")
        TestSupport.expect(drop("Thank you.", [0.474, 1.0, 1.0]), "90 Hz buzz")
        TestSupport.expect(drop("Bye.", [0.191, 1.0]), "200 Hz tone")
        TestSupport.expect(drop(" thanks for watching! ", [0.2, 0.95, 0.9, 0.85]), "any stock phrase, ! ending")

        // Measured real speech of the same phrases comes through.
        TestSupport.expect(!drop("Thank you.", [0.189, 0.99, 0.484]), "real, unsure start, unsure end")
        TestSupport.expect(!drop("Thank you.", [0.472, 0.98, 0.396]), "real, robotic voice")
        TestSupport.expect(!drop("Thank you.", [0.937, 0.98, 0.898]), "real, sure start")
        TestSupport.expect(!drop("Bye.", [0.184, 0.524]), "real quiet bye")
        TestSupport.expect(!drop("Thanks for watching.", [0.161, 0.88, 0.91, 0.597]), "real thanks for watching")

        // Boundaries: first token strictly below 0.5, every later token at least 0.8.
        TestSupport.expect(!drop("Thank you.", [0.5, 1.0, 1.0]), "first at ceiling")
        TestSupport.expect(drop("Thank you.", [0.4999, 1.0, 1.0]), "first just below ceiling")
        TestSupport.expect(drop("Thank you.", [0.1, 0.8, 0.8]), "rest at floor")
        TestSupport.expect(!drop("Thank you.", [0.1, 0.99, 0.7999]), "one later token below floor")

        // Shapes the rule never judges.
        TestSupport.expect(!drop("You", [0.39]), "one token: no rest to judge")
        TestSupport.expect(!drop("Thank you", [0.1, 0.99]), "no ending punctuation")
        TestSupport.expect(!drop("Thank you.", [0.1]), "too few tokens")
        TestSupport.expect(!drop("Thank you.", []), "no probabilities")
        TestSupport.expect(!drop("", [0.1, 0.99]), "empty")

        // Non-stock text is never dropped, whatever the signal says.
        for text in ["Thank you, Jordan.", "Thank you for the notes.", "Okay.", "Hello.", "Thanks.", "Beep.", "Yes."] {
            TestSupport.expect(!drop(text, [0.01, 1.0, 1.0, 1.0, 1.0]), "non-stock: \(text)")
        }
        TestSupport.expectEqual(F.normalized("  “Thank you.” \n"), "thank you")

        // The run log notes when the filter fired.
        var timings = DictationTimings(audioSeconds: 1.46, modelWaitMs: 0, audioDecodeMs: 1, whisperMs: 5.7, rulesMs: 0)
        timings.droppedStockPhrase = true
        TestSupport.expectEqual(
            timings.summary,
            "audio 1.46 s · model wait 0.0 ms · decode 1.0 ms · whisper 5.7 ms · rules 0.0 ms · stock-phrase filter fired"
        )
        TestSupport.expectEqual(DictationTimings.audioSeconds(inSummary: timings.summary), 1.46)
    }

    /// The meter's tap follows one rule, whatever order events arrive in.
    private static func levelMeterPlan() {
        typealias Plan = JotLevelMeterPlan
        // Starts only when wanted, allowed and the recorder is not using the microphone.
        TestSupport.expectEqual(Plan.action(wanted: true, recorderBusy: false, authorized: true, running: false), .start)
        TestSupport.expectEqual(Plan.action(wanted: true, recorderBusy: true, authorized: true, running: false), .none)
        TestSupport.expectEqual(Plan.action(wanted: true, recorderBusy: false, authorized: false, running: false), .none)
        TestSupport.expectEqual(Plan.action(wanted: false, recorderBusy: false, authorized: true, running: false), .none)
        // Lets go the moment any condition fails.
        TestSupport.expectEqual(Plan.action(wanted: true, recorderBusy: true, authorized: true, running: true), .stop)
        TestSupport.expectEqual(Plan.action(wanted: false, recorderBusy: false, authorized: true, running: true), .stop)
        TestSupport.expectEqual(Plan.action(wanted: true, recorderBusy: false, authorized: false, running: true), .stop)
        TestSupport.expectEqual(Plan.action(wanted: true, recorderBusy: false, authorized: true, running: true), .none)
        // Wanted but not running is never a resting state: it keeps asking.
        TestSupport.expect(Plan.shouldKeepChecking(wanted: true, running: false), "Retries while wanted and off")
        TestSupport.expect(!Plan.shouldKeepChecking(wanted: true, running: true), "Stops asking once running")
        TestSupport.expect(!Plan.shouldKeepChecking(wanted: false, running: false), "Stops asking when not wanted")
    }
}
