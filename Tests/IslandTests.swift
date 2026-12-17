import Foundation

/// The island's pure parts: its search, its shortcut, and what it reads of
/// the app behind it.
enum IslandTests {
    static func run() {
        testSettingsMatchByWord()
        testHistoryEveryWord()
        testNonLatinHasNoSoundKey()
        testAddWordRow()
        testBoldWords()
        testReadingComesFirst()
        testAnswerLeadIsTheTurnsStart()
        testOpenShortcutIsAOneShot()
        testOpenShortcutDuringFnHoldIsAChord()
        testFieldKind()
        testOnlyLiveStatesRunAClock()
        testLineReadingValidation()
        testLineReadingRefusals()
        testMisheardReplacementIsSafe()
        testCaseMatchingReplacement()
        testChangeMustBeNamedInTheLine()
        testClosedWindowIsTheLargeTarget()
        testIslandStaysAboveTheDock()
    }

    /// The window is the click target (the window server routes by window):
    /// closed, it always holds the 120×36 target around the pill. It used to
    /// hug the 36×8 pill + 4 pt (44×16), so a click a few points off went to
    /// the app beneath.
    private static func testClosedWindowIsTheLargeTarget() {
        for shape in [CGSize(width: 36, height: 8), CGSize(width: 52, height: 22), CGSize(width: 90, height: 26),
                      CGSize(width: 300, height: 32)] {
            let r = IslandGeometry.closedExtent(shape: shape, pillInset: 5)
            let t = IslandGeometry.restHitTarget
            TestSupport.expect(r.width >= t.width && r.minX <= -t.width / 2 && r.maxX >= t.width / 2,
                               "\(shape): the window spans the target's width")
            TestSupport.expect(r.maxY >= 9 + t.height / 2 - 1 && r.minY <= 1, "\(shape): and its height, from the screen edge up")
            TestSupport.expect(r.width >= shape.width && r.maxY >= 5 + shape.height, "\(shape): and the shape itself")
        }
    }

    /// The capsule sits above a visible Dock: below it, the Dock (a level up)
    /// takes every click ("I literally can't click on it").
    private static func testIslandStaysAboveTheDock() {
        let frame = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let visible = CGRect(x: 0, y: 101, width: 1728, height: 983)
        TestSupport.expectEqual(FlowPillGeometry.workArea(frame: frame, visibleFrame: visible, fullScreenSpace: false).minY, 101)
        TestSupport.expectEqual(FlowPillGeometry.workArea(frame: frame, visibleFrame: visible, fullScreenSpace: true).minY, 0)
    }

    /// A change the line never names is refused: the small model's habit of
    /// mapping an unsupported ask onto the nearest setting (measured by
    /// `make island-eval`).
    private static func testChangeMustBeNamedInTheLine() {
        func read(_ json: String, _ line: String) -> IslandReading? { IslandInstruction.validate(json, line: line) }
        TestSupport.expectEqual(read(#"{"kind":"spell","word":"Minna","misheard":"Min"}"#, "Minna, not Min"),
                                .change(.spell(word: "Minna", misheard: "Min")))
        TestSupport.expectEqual(read(#"{"kind":"spell","word":"Minna","misheard":"Min"}"#, "dinner with Ana"),
                                .unsupported(about: nil))
        TestSupport.expectEqual(read(#"{"kind":"style","where":"work","style":"casual"}"#, "don't use exclamation marks at work"),
                                .unsupported(about: nil))
        TestSupport.expectEqual(read(#"{"kind":"style","where":"ai","style":"casual"}"#, "less formal when I talk to Claude"),
                                .change(.style(kind: .aiAndCode, style: .casual)))
        TestSupport.expectEqual(read(#"{"kind":"replace","say":"always sign","type":"Quinn"}"#, "always sign my emails Quinn"),
                                .unsupported(about: nil))
        TestSupport.expectEqual(read(#"{"kind":"replace","say":"brb","type":"be right back"}"#, "brb means be right back"),
                                .change(.replace(say: "brb", type: "be right back")))
        TestSupport.expectEqual(read(#"{"kind":"setting","name":"sounds","on":false}"#, "stop the beeping"),
                                .change(.toggle(.sounds, on: false)))
        TestSupport.expectEqual(read(#"{"kind":"setting","name":"sounds","on":false}"#, "be quiet"), .unsupported(about: nil))
        TestSupport.expect(read(#"{"kind":"polish","mode":"off"}"#, #"{"kind":"polish","mode":"off"}"#) == nil,
                           "A reply that echoes the line is no answer")
    }

    private static func reading(_ json: String) -> IslandReading? { IslandInstruction.validate(json) }

    /// The model's answer becomes a change only in a shape Jott can hold.
    private static func testLineReadingValidation() {
        TestSupport.expectEqual(reading(#"{"kind":"spell","word":"Minna","misheard":"Min"}"#),
                                .change(.spell(word: "Minna", misheard: "Min")))
        TestSupport.expectEqual(reading(#"{"kind":"spell","word":"Anaïs","misheard":null}"#),
                                .change(.spell(word: "Anaïs", misheard: nil)))
        TestSupport.expectEqual(reading("Sure!\n```json\n{\"kind\":\"spell\",\"word\":\"Minna\"}\n```"),
                                .change(.spell(word: "Minna", misheard: nil)))
        TestSupport.expectEqual(reading(#"{"kind":"replace","say":"sig","type":"Quinn"}"#),
                                .change(.replace(say: "sig", type: "Quinn")))
        TestSupport.expectEqual(reading(#"{"kind":"style","where":"friends","style":"very casual"}"#),
                                .change(.style(kind: .personal, style: .veryCasual)))
        TestSupport.expectEqual(reading(#"{"kind":"style","where":"everywhere","style":"formal"}"#),
                                .change(.style(kind: nil, style: .formal)))
        TestSupport.expectEqual(reading(#"{"kind":"setting","name":"sounds","on":false}"#),
                                .change(.toggle(.sounds, on: false)))
        TestSupport.expectEqual(reading(#"{"kind":"polish","mode":"best"}"#), .change(.polish(.max)))
        TestSupport.expectEqual(reading(#"{"kind":"keep","for":"30 days"}"#), .change(.keepHistory(.thirtyDays)))
        TestSupport.expectEqual(reading(#"{"kind":"search"}"#), .search)
        TestSupport.expectEqual(reading(#"{"kind":"unsupported","about":"no exclamation marks at work"}"#),
                                .unsupported(about: "no exclamation marks at work"))
        TestSupport.expectEqual(IslandInstruction.sentence(.spell(word: "Minna", misheard: "Min")), "Spell it Minna, not Min")
        TestSupport.expect(!IslandInstruction.isWorthReading("Minna"), "One word is a search, not read")
        TestSupport.expect(IslandInstruction.isWorthReading("Minna, not Min"), "A short line is read")
    }

    /// Anything the settings can't hold is refused, never guessed at.
    private static func testLineReadingRefusals() {
        for bad in [
            "", "not json", "{}", #"{"kind":"delete everything"}"#,
            #"{"kind":"spell"}"#, #"{"kind":"spell","word":""}"#,
            #"{"kind":"spell","word":"<b>Minna</b>"}"#,
            #"{"kind":"spell","word":"one two three four five"}"#,
            #"{"kind":"replace","say":"sig"}"#, #"{"kind":"replace","say":"sig","type":"SIG"}"#,
            #"{"kind":"style","where":"slack","style":"casual"}"#,
            #"{"kind":"style","where":"work","style":"shouty"}"#,
            #"{"kind":"setting","name":"accessibility","on":false}"#,
            #"{"kind":"setting","name":"sounds","on":"no"}"#,
            #"{"kind":"polish","mode":"turbo"}"#, #"{"kind":"keep","for":"2 days"}"#,
        ] {
            TestSupport.expect(reading(bad) == nil, "Refused: \(bad)")
        }
        TestSupport.expectEqual(reading(#"{"kind":"spell","word":"Minna","misheard":"Minna"}"#),
                                .change(.spell(word: "Minna", misheard: nil)))
    }

    /// A misheard form is rewritten only when that can't hit an everyday word.
    private static func testMisheardReplacementIsSafe() {
        let min = IslandInstruction.replacementFor(word: "Minna", misheard: "Min")
        TestSupport.expect(min?.heard == "Min" && min?.matchCase == true, "Min with a capital: exact-case replacement")
        TestSupport.expect(IslandInstruction.replacementFor(word: "Minna", misheard: "min") == nil,
                           "A short lowercase word stays a spelling hint")
        TestSupport.expect(IslandInstruction.replacementFor(word: "iPhone", misheard: "iphone") == nil,
                           "Only capitals differ: the spelling is enough")
        TestSupport.expect(IslandInstruction.replacementFor(word: "Kubernetes", misheard: "cube nettie's")?.matchCase == false,
                           "Several lowercase words: replaced, any case")
        TestSupport.expect(IslandInstruction.replacementFor(word: "Minna", misheard: nil) == nil, "No misheard form, no replacement")
    }

    /// "Min" the name becomes Minna; "min" the minute stays.
    private static func testCaseMatchingReplacement() {
        let rule = DictionaryReplacement(heard: "Min", written: "Minna", matchCase: true)
        TestSupport.expectEqual(ReplacementRules.apply([rule], to: "Ask Min about the 5 min call.").text,
                                "Ask Minna about the 5 min call.")
        let any = DictionaryReplacement(heard: "Min", written: "Minna")
        TestSupport.expectEqual(ReplacementRules.apply([any], to: "5 min").text, "5 Minna")
    }

    /// A resting Jott schedules no frames: only listening and polishing tick
    /// (a rest ripple that never stopped cost ~10% CPU at rest).
    private static func testOnlyLiveStatesRunAClock() {
        for mode in [IslandTickClock.Mode.rest, .hover, .filling, .blocked] {
            TestSupport.expect(!IslandTickClock.runs(mode), "\(mode) draws once and runs no clock")
        }
        TestSupport.expect(IslandTickClock.runs(.listening) && IslandTickClock.runs(.sweep), "Listening and polishing tick")
    }

    private static func entry(_ text: String, minutesAgo: Double = 1, status: DictationEntry.Status = .normal) -> DictationEntry {
        DictationEntry(date: Date(timeIntervalSinceNow: -60 * minutesAgo), text: text, status: status)
    }

    private static func search(_ q: String, _ entries: [DictationEntry] = [], words: [String] = [],
                               known: Set<String> = []) -> IslandResults {
        IslandSearch.results(for: q, index: IslandSearch.Index(entries), words: words,
                             app: (name: "Slack", kind: .work), isKnownWord: { known.contains($0.lowercased()) })
    }

    private static func settings(_ r: IslandResults) -> [IslandSetting] {
        r.items.compactMap { if case .setting(let s) = $0 { return s } else { return nil } }
    }

    private static func said(_ r: IslandResults) -> [String] {
        r.items.compactMap { if case .said(let e) = $0 { return e.text } else { return nil } }
    }

    private static func added(_ r: IslandResults) -> String? {
        r.items.lazy.compactMap { if case .addWord(let w) = $0 { return w } else { return nil } }.first
    }

    /// A whole word ranks above the start of one; the app in front finds its kind.
    private static func testSettingsMatchByWord() {
        TestSupport.expectEqual(search("pol").hit, .setting(.polish))
        TestSupport.expectEqual(search("sounds").hit, .setting(.sounds))
        TestSupport.expect(settings(search("mic")).contains(.microphone), "mic finds Microphone")
        TestSupport.expectEqual(search("open at login").hit, .setting(.openAtLogin))
        TestSupport.expectEqual(search("email").hit, .setting(.writing(.email)))
        TestSupport.expectEqual(search("slack").hit, .setting(.writing(.work)))
        TestSupport.expect(!settings(search("ish")).contains(.polish), "Settings match from a word's start only")
        TestSupport.expect(settings(search("jott not jot")).isEmpty, "A small word starts no setting (not → notes)")
        TestSupport.expectEqual(search("enter").hit, .setting(.pressEnter))
        TestSupport.expectEqual(search("macro").hit, .setting(.voiceMacros))
        TestSupport.expectEqual(search("hands free").hit, .setting(.handsFree))
        TestSupport.expectEqual(search("paste last").hit, .setting(.pasteLast))
        TestSupport.expectEqual(search("quit").hit, .setting(.about))
        TestSupport.expect(search("   ").isEmpty && search("a").isEmpty, "Under two letters finds nothing")
    }

    /// What you said: every word of the line starts one of its words, newest first.
    private static func testHistoryEveryWord() {
        let entries = [
            entry("Dinner with Anaïs tonight, she's bringing the salad."),
            entry("Pushed the fix for the onboarding crash."),
            entry("Didn't catch that", status: .nothingHeard),
        ]
        TestSupport.expectEqual(said(search("onboard crash", entries)), ["Pushed the fix for the onboarding crash."])
        TestSupport.expectEqual(said(search("anais", entries)).count, 1)   // accents folded
        TestSupport.expect(said(search("onboarding salad", entries)).isEmpty, "Every word must match")
        TestSupport.expect(said(search("catch", entries)).isEmpty, "Failed rows have no text to find")
        let many = (0..<10).map { entry("Lunch plan number \($0)", minutesAgo: Double($0)) }
        let r = search("lunch", many)
        TestSupport.expectEqual(said(r).first, "Lunch plan number 0")
        TestSupport.expectEqual(r.inline.count, 2)
        TestSupport.expectEqual(r.more.count, 4)
    }

    private static func testNonLatinHasNoSoundKey() {
        TestSupport.expectEqual(IslandSearch.soundKey("東京"), "")
        TestSupport.expectEqual(IslandSearch.soundKey("שלום"), "")
        TestSupport.expectEqual(IslandSearch.soundKey("anise"), IslandSearch.soundKey("Anaïs"))
        TestSupport.expect(said(search("会議は東京で", [entry("会議は東京で")])).count == 1, "Other scripts still match literally")
    }

    /// One unknown word: offered to Your words when misheard or name-like;
    /// a common word, a phrase or a word already there never is.
    private static func testAddWordRow() {
        let misheard = [entry("Dinner with Anise tonight."), entry("Yes please, Saturday morning works.")]
        TestSupport.expectEqual(search("Anaïs", misheard).hit, .addWord("Anaïs"))
        TestSupport.expect(said(search("Anaïs", misheard)).contains("Dinner with Anise tonight."), "The mishearing shows")
        TestSupport.expect(added(search("Anaïs", misheard, words: ["anaïs"])) == nil, "No offer for a word already there")
        TestSupport.expectEqual(added(search("quokkr")), "Quokkr")
        TestSupport.expect(added(search("zebra", known: ["zebra"])) == nil, "A common word is not a name")
        TestSupport.expect(added(search("Saturday morning", misheard)) == nil, "A phrase is never offered to Words")
    }

    /// What you said is the top hit only once the line turns out to be a
    /// search (or can't be read at all): never while the model is reading it,
    /// never over a change it read, and a read that ran out of time says so.
    private static func testReadingComesFirst() {
        let entries = [entry("Lunch plans for Friday, the usual place."), entry("Lunch plans moved to noon.")]
        let found = search("lunch plans", entries)
        func rank(_ line: IslandLineState) -> IslandResults {
            IslandSearch.rank(found, line: line, style: { _ in .casual }, query: "lunch plans", paused: true)
        }
        let change = IslandChange.style(kind: .email, style: .formal)
        TestSupport.expect(found.hit != nil, "The search alone finds something")
        let reading = rank(.reading)
        TestSupport.expect(reading.pending && reading.hit == nil, "Reading: nothing is the top hit")
        TestSupport.expect(!reading.inline.isEmpty, "Reading: what was found waits below")
        TestSupport.expectEqual(rank(.answered(.change(change))).hit, .change(change))
        if case .said = rank(.answered(.search)).hit {} else { TestSupport.expect(false, "A search: what you said is the top hit") }
        let loading = rank(.gettingReady)
        TestSupport.expect(loading.pending && loading.gettingReady && loading.hit == nil && !loading.retry,
                           "Model still loading: Getting ready, never a failure, no top hit")
        let late = rank(.timedOut)
        TestSupport.expect(late.retry && late.hit == nil, "Out of time: Try again, no top hit")
        TestSupport.expect(rank(.unavailable(.failed)).retry, "An engine error: Try again too")
        if case .said = rank(.unavailable(.notReady)).hit {} else { TestSupport.expect(false, "Model not loaded: a plain search") }
        let cant = rank(.answered(.unsupported(about: "exclamation marks")))
        TestSupport.expect(cant.hit == nil && cant.note == .cantYet("exclamation marks"), "Can't-yet answers first")
        TestSupport.expect(rank(.answered(.change(.style(kind: .email, style: .casual)))).note
                           == .already("Email is already Casual."), "Already set says so")
    }

    /// A read processes only its own line after the task part every read
    /// shares, which the island processes ahead (`PolishAnswer.lead`).
    private static func testAnswerLeadIsTheTurnsStart() {
        let turn = PolishAnswer.turn(task: "the task", input: "the line")
        let lead = PolishAnswer.lead(task: "the task")
        TestSupport.expectEqual(Array(turn.prefix(lead.count)), lead)
        TestSupport.expect(!lead.contains { $0.text.contains("the line") }, "The lead holds no line")
    }

    /// The words of a line set in bold, unless that is all of it.
    private static func testBoldWords() {
        let t = "Can we push the launch review to Saturday instead?"
        TestSupport.expectEqual(IslandSearch.boldRanges(in: t, for: "sat").map { String(t[$0]) }, ["Saturday"])
        TestSupport.expect(IslandSearch.boldRanges(in: "Sounds", for: "sounds").isEmpty, "All bold is no bold")
    }

    private static let control: UInt16 = 59, option: UInt16 = 58, fn: UInt16 = 63, j: UInt16 = 38

    private static func reduce(_ events: [ShortcutInputEvent], _ c: ShortcutConfiguration)
        -> (state: ShortcutInputState, emitted: [ShortcutEvent], consumed: [ShortcutConsumeDecision]) {
        var state = ShortcutInputState()
        var emitted: [ShortcutEvent] = []
        var consumed: [ShortcutConsumeDecision] = []
        for e in events {
            let r = ShortcutMatcher.reduce(state: state, event: e, configuration: c)
            state = r.state
            emitted += r.emittedEvents
            consumed.append(r.consumeDecision)
        }
        return (state, emitted, consumed)
    }

    /// ⌃⌥J fires once on the leading edge and its J never reaches the app.
    private static func testOpenShortcutIsAOneShot() {
        let c = ShortcutConfiguration(hold: .defaultHold, toggle: .defaultToggle, openIsland: .defaultOpenIsland)
        let r = reduce([
            .modifierChanged(keyCode: control, isDown: true),
            .modifierChanged(keyCode: option, isDown: true),
            .keyChanged(keyCode: j, isDown: true, isRepeat: false),
            .keyChanged(keyCode: j, isDown: true, isRepeat: true),
            .keyChanged(keyCode: j, isDown: false, isRepeat: false),
        ], c)
        TestSupport.expectEqual(r.emitted, [.openIslandTriggered])
        TestSupport.expectEqual(r.consumed[2], .consume)
        // A plain J types as usual.
        let plain = reduce([.keyChanged(keyCode: j, isDown: true, isRepeat: false)], c)
        TestSupport.expect(plain.emitted.isEmpty && plain.consumed == [.passthrough], "J alone is the user's")
        // Off (the island disabled): nothing.
        let off = reduce([
            .modifierChanged(keyCode: control, isDown: true), .modifierChanged(keyCode: option, isDown: true),
            .keyChanged(keyCode: j, isDown: true, isRepeat: false),
        ], ShortcutConfiguration(hold: .defaultHold, toggle: .defaultToggle))
        TestSupport.expect(off.emitted.isEmpty, "No open event without the binding")
    }

    /// fn J (a user's choice): the open event comes first, and the fn press
    /// is a chord, so its release is never taken for a tap.
    private static func testOpenShortcutDuringFnHoldIsAChord() {
        let fnJ = ShortcutBinding(keyCode: j, keyDisplay: "J", modifiers: [.function], kind: .key, preset: nil)
        let c = ShortcutConfiguration(hold: .defaultHold, toggle: .disabled, openIsland: fnJ)
        let r = reduce([
            .modifierChanged(keyCode: fn, isDown: true),
            .keyChanged(keyCode: j, isDown: true, isRepeat: false),
        ], c)
        TestSupport.expectEqual(r.emitted, [.holdActivated, .openIslandTriggered])
        TestSupport.expect(r.state.holdChordSeen, "fn J is a chord")
        let controller = DictationShortcutSessionController()
        _ = controller.handle(event: .holdActivated, isTranscribing: false)
        TestSupport.expect(controller.handle(event: .openIslandTriggered, isTranscribing: false) == nil,
                           "The session controller ignores the open event")
    }

    private static func testFieldKind() {
        typealias P = ScreenContextPolicy
        TestSupport.expectEqual(P.fieldKind(role: "AXTextArea", subrole: nil, valueSettable: false), .text)
        TestSupport.expectEqual(P.fieldKind(role: "AXWebArea", subrole: nil, valueSettable: false), .text)
        TestSupport.expectEqual(P.fieldKind(role: "AXTextField", subrole: "AXSecureTextField", valueSettable: true), .secure)
        TestSupport.expectEqual(P.fieldKind(role: "AXGroup", subrole: nil, valueSettable: true), .text)
        TestSupport.expectEqual(P.fieldKind(role: "AXList", subrole: nil, valueSettable: false), .none)
        TestSupport.expectEqual(P.fieldKind(role: nil, subrole: nil, valueSettable: false), .none)
    }
}
