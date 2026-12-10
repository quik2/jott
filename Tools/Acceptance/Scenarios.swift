import AppKit
import Foundation

/// What one scenario found.
struct Outcome {
    var failures: [String] = []
    var notes: [String] = []
    var passed: Bool { failures.isEmpty }

    mutating func expect(_ condition: Bool, _ message: @autoclosure () -> String) {
        if !condition { failures.append(message()) }
    }

    mutating func note(_ text: String) { notes.append(text) }
}

struct Scenario {
    let name: String
    let title: String
    let run: (Context) throws -> Outcome
}

/// Shared helpers for scenarios: the app link, the fixtures, timing samples.
final class Context: @unchecked Sendable {
    let link: AppLink
    let fixtures: Fixtures
    let runnerBundleID: String
    /// The second paste-target app (the Makefile names it after the runner).
    let otherBundleID: String
    var releaseToPaste: [Double] = []

    init(link: AppLink, fixtures: Fixtures) {
        self.link = link
        self.fixtures = fixtures
        runnerBundleID = Bundle.main.bundleIdentifier ?? ""
        otherBundleID = runnerBundleID.replacingOccurrences(of: ".acceptance-target", with: ".acceptance-other")
    }

    // MARK: Before each scenario

    /// The app at rest (not recording or transcribing, no card), nothing
    /// substituted, the target frontmost, key and empty.
    func reset(substitute fixture: String? = nil) throws {
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            let s = link.state()
            if s["isRecording"] as? Bool == false, s["isTranscribing"] as? Bool == false,
               (s["notice"] as? String ?? "").isEmpty {
                break
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        Input.shared.releaseAll()
        link.substitute(fixture.map { fixtures[$0].url })
        guard Target.focus() else { throw AppLink.CommandError(description: "could not make the paste target frontmost") }
        Target.clear()
        Thread.sleep(forTimeInterval: 0.1)
    }

    // MARK: Gestures

    func holdFn(_ seconds: TimeInterval) {
        Input.shared.fnDown()
        Thread.sleep(forTimeInterval: seconds)
        Input.shared.fnUp()
    }

    /// fn pressed and let go quickly, as a press that should finish hands-free.
    func pressFn() {
        Input.shared.fnDown()
        Thread.sleep(forTimeInterval: 0.12)
        Input.shared.fnUp()
    }

    /// Holds fn for `seconds` with `fixture` substituted and waits for the
    /// paste. Returns the pasted text and the time from release to paste.
    func dictate(_ fixture: String, hold seconds: TimeInterval = 1.5, timeout: TimeInterval = 30)
        -> (text: String, latency: Double?, mark: UInt64) {
        link.substitute(fixtures[fixture].url)
        let mark = link.mark()
        Input.shared.fnDown()
        Thread.sleep(forTimeInterval: seconds)
        let released = ProcessInfo.processInfo.systemUptime
        Input.shared.fnUp()
        let pasted = link.waitFor("pasted", since: mark, timeout: timeout)
        let text = pasted == nil ? Target.text : Target.waitForText(timeout: 3)
        return (text, pasted.map { $0.time - released }, mark)
    }

    // MARK: The pill

    struct PillGeometry {
        let raw: [String: Any]
        func rect(_ key: String) -> CGRect? {
            guard let r = raw[key] as? [String: Any],
                  let x = (r["x"] as? NSNumber)?.doubleValue, let y = (r["y"] as? NSNumber)?.doubleValue,
                  let w = (r["w"] as? NSNumber)?.doubleValue, let h = (r["h"] as? NSNumber)?.doubleValue else { return nil }
            return CGRect(x: x, y: y, width: w, height: h)
        }
        func point(_ key: String) -> CGPoint? {
            guard let p = raw[key] as? [String: Any],
                  let x = (p["x"] as? NSNumber)?.doubleValue, let y = (p["y"] as? NSNumber)?.doubleValue else { return nil }
            return CGPoint(x: x, y: y)
        }
    }

    func pill() throws -> PillGeometry {
        PillGeometry(raw: try link.command("pillGeometry"))
    }

    /// The pill window as the window server lists it (owner "Jott", 512 x 614),
    /// in AppKit coordinates. Checks the app's own report against reality.
    func pillWindowFromWindowServer() -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        for window in list where window[kCGWindowOwnerName as String] as? String == "Jott" {
            guard let dict = window[kCGWindowBounds as String] as? NSDictionary,
                  let b = CGRect(dictionaryRepresentation: dict),
                  abs(b.width - 512) < 1, abs(b.height - 614) < 1 else { continue }
            return CGRect(x: b.minX, y: primaryHeight - b.maxY, width: b.width, height: b.height)
        }
        return nil
    }

    /// Clicks a point on Jott's pill window, and only there: the pointer is
    /// moved first, and the click is posted only once the pill has stopped
    /// letting clicks through at that point (its 30 Hz poll) and the
    /// runner is still in front, so a click can never reach another app.
    func safeClick(at point: CGPoint, press: TimeInterval, what: String) throws {
        Input.shared.move(to: point)
        let deadline = Date().addingTimeInterval(1.0)
        var accepting = false
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
            if let g = try? pill(), g.raw["ignoresMouse"] as? Bool == false,
               let panel = g.rect("panel"), panel.contains(point) {
                accepting = true
                break
            }
        }
        guard accepting else {
            let g = (try? pill())?.raw ?? [:]
            throw AppLink.CommandError(description: "\(what): the pill window lets clicks through at \(point), so no click was sent; geometry \(g)")
        }
        guard Target.onMain({ NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier }) else {
            throw AppLink.CommandError(description: "\(what): the paste target is not in front, so no click was sent")
        }
        Thread.sleep(forTimeInterval: 0.1)
        Input.shared.click(at: point, settle: 0, press: press)
        Thread.sleep(forTimeInterval: 0.05)
        Input.shared.move(to: Target.onMain { Target.shared.clickPoint })
    }

    /// Clicks the resting pill to start hands-free.
    func clickRestingPill(press: TimeInterval = 0.08) throws {
        let g = try pill()
        guard let pill = g.rect("pill") else { throw AppLink.CommandError(description: "no pill rect") }
        try safeClick(at: CGPoint(x: pill.midX, y: pill.midY), press: press, what: "resting pill")
    }

    func clickHandsFreeButton(_ key: String, press: TimeInterval) throws {
        let g = try pill()
        guard let center = g.point(key) else { throw AppLink.CommandError(description: "no \(key)") }
        try safeClick(at: center, press: press, what: key)
    }

    /// Clicks the notice card's action ("Undo") or close button.
    func clickNotice(_ key: String, press: TimeInterval) throws {
        // The card grows in with a spring: wait until the button stops moving.
        var rect: CGRect?
        var previous: CGRect?
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            let now = try pill().rect(key)
            if let now, now == previous { rect = now; break }
            previous = now
            Thread.sleep(forTimeInterval: 0.12)
        }
        guard let rect else { throw AppLink.CommandError(description: "no \(key) on the card") }
        try safeClick(at: CGPoint(x: rect.midX, y: rect.midY), press: press, what: key)
    }

    func waitForState(_ timeout: TimeInterval, _ predicate: ([String: Any]) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate(link.state()) { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return false
    }

    var audioDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Jott/audio", isDirectory: true)
    }

    func history() -> [[String: Any]] {
        ((try? link.command("history"))?["rows"] as? [[String: Any]]) ?? []
    }

    func names(_ events: [AppEvent]) -> [String] { events.map(\.name) }

    /// Indices of the first occurrence of each name, in order; nil if missing or out of order.
    func inOrder(_ events: [AppEvent], _ names: [String]) -> Bool {
        var index = 0
        for name in names {
            guard let found = events[index...].firstIndex(where: { $0.name == name }) else { return false }
            index = found + 1
        }
        return true
    }
}

// MARK: - The scenarios

enum Scenarios {
    static let sentenceA = "The quick brown fox jumps over the lazy dog near the old stone bridge."
    static let sentenceB = "Please send the quarterly report to the whole team before Friday."
    static let sentenceC = "We should plan a short trip to the mountains this summer."

    static func makeFixtures(_ f: Fixtures) throws {
        try f.speech("fox-samantha", .samantha, sentenceA)
        try f.speech("report-daniel", .daniel, sentenceB)
        try f.speech("trip-karen", .karen, sentenceC)
        try f.speech("short-samantha", .samantha, "Meet me at the station at noon.")
        try f.speech("fillers-daniel", .daniel, "Um, so I think, like, we should, uh, ship it on Friday.",
                     expected: "So I think we should ship it on Friday.", optional: ["like", "um", "uh"])
        try f.speech("replace-samantha", .samantha, "I use blue harbor's pill every day.",
                     expected: "I use BlueHarbor-9's pill every day.")
        try f.speech("lunch-karen", .karen, "Hey, are you free for lunch tomorrow? Let's do twelve if that works for you.",
                     expected: "Hey, are you free for lunch tomorrow? Let's do 12 if that works for you.",
                     optional: ["12", "twelve"])
        try f.speech("long-daniel", .daniel, """
            This is a longer dictation to check that a long recording goes through the whole pipeline. \
            I am going to talk about the plan for next week, so there is enough audio to work with. \
            On Monday we review the designs and agree on the scope. On Tuesday the team starts building \
            the first version, and on Wednesday we test it with a few friends. Thursday is for fixing \
            whatever they found, and on Friday we write down what we learned and decide what comes next. \
            That should be plenty of speech for this test, so I will stop here and let it transcribe.
            """)
        for (i, text) in ["Open the window please.", "Add milk to the shopping list.", "Call the dentist tomorrow.",
                          "The meeting moved to three.", "Thanks for the quick reply.", "Let us start with the budget.",
                          "I will be there in ten minutes.", "Water the plants on Sunday.",
                          "Book a table for two.", "Remember to charge the laptop."].enumerated() {
            let voice = Voice.allCases[i % 3]
            try f.speech("burst-\(i)", voice, text, optional: ["3", "three", "10", "ten", "2", "two", "let's", "let", "us"])
        }
        try f.quiet("silence-4s", seconds: 4, noise: 0)
        try f.padded("short-then-silence", "short-samantha", silence: 40)
        try f.speech("long-karen", .karen, """
            Here is a second long dictation, in another voice, so two long recordings can wait in line together. \
            It talks about a garden: in spring we plant beans and peas along the fence, then tomatoes and \
            peppers once the nights are warm. In summer the beans climb, the tomatoes need tying up every \
            few days, and the peppers ripen slowly in the sun. By autumn we pick what is left, dig in compost \
            for next year, and write down which plants did well and which ones we will not grow again.
            """)
        try f.joined("longer-mix", ["long-daniel", "long-karen"])
        try f.corrupt("corrupt")
        try f.joined("longest-mix", ["longer-mix", "longer-mix"])
        try f.quiet("roomnoise-4s", seconds: 4, noise: 0.003)
    }

    static let all: [Scenario] = [
        Scenario(name: "hold-basic", title: "Hold fn 3 s with speech: pasted once, row written, events in order", run: holdBasic),
        Scenario(name: "hold-voices", title: "Hold fn: two more voices and sentences", run: holdVoices),
        Scenario(name: "hold-fillers", title: "Hold fn: filler words are removed", run: holdFillers),
        Scenario(name: "tap", title: "Tap fn (under 0.3 s): nothing recorded or pasted, hint rate-limited", run: tap),
        Scenario(name: "latch", title: "fn, then Space: hands-free, no space typed, fn finishes", run: latch),
        Scenario(name: "latch-same-turn", title: "fn down and Space down back to back: no space typed", run: latchSameTurn),
        Scenario(name: "latch-space-held", title: "Space held (repeats) while latching: nothing typed", run: latchSpaceHeld),
        Scenario(name: "latch-ends", title: "Latched dictation ends by toggle shortcut, stop button, Esc", run: latchEnds),
        Scenario(name: "space-passthrough", title: "Space without fn, and Space while hands-free, reach the app", run: spacePassthrough),
        Scenario(name: "toggle-shortcut", title: "fn + Command starts hands-free; release in either order; fn finishes", run: toggleShortcut),
        Scenario(name: "pill-click-stop", title: "Click the resting pill, finish with the stop button", run: pillClickStop),
        Scenario(name: "pill-click-fn", title: "Click the resting pill, finish with one fn press", run: pillClickFn),
        Scenario(name: "pill-click-toggle", title: "Click the resting pill, finish with one fn + Command press", run: pillClickToggle),
        Scenario(name: "cancel-esc-undo", title: "Cancel with Esc after 2 s, card, Undo pastes and writes a row", run: cancelEscUndo),
        Scenario(name: "cancel-x-undo-fast", title: "Cancel with a fast click on X, fast click on Undo", run: cancelXUndoFast),
        Scenario(name: "cancel-expire", title: "Cancel, let the card run out: nothing pasted, no row, file deleted", run: cancelExpire),
        Scenario(name: "cancel-close-fast", title: "Cancel, fast click on the card's close: nothing kept", run: cancelCloseFast),
        Scenario(name: "cancel-short", title: "Cancel under 1 s: no card", run: cancelShort),
        Scenario(name: "esc-transcribing", title: "Esc while a long dictation transcribes: Undo offered and works", run: escTranscribing),
        Scenario(name: "silence-retry", title: "Silence: Nothing heard row; Retry with speech fills it in", run: silenceRetry),
        Scenario(name: "room-noise", title: "Room noise: nothing pasted, no invented text", run: roomNoise),
        Scenario(name: "replacement", title: "Replacement blue harbor -> BlueHarbor-9 under Very casual", run: replacement),
        Scenario(name: "styles", title: "Formal, Casual, Very casual give the documented differences", run: styles),
        Scenario(name: "paste-last", title: "Paste-last shortcut set to Control-Option-V pastes the last dictation", run: pasteLast),
        Scenario(name: "level-meter", title: "Opening Settings leaves the mic alone; a mic test yields to a dictation, resumes, stops", run: levelMeter),
        Scenario(name: "ten-fast", title: "Ten dictations back to back: ten pastes, pill back at rest", run: tenFast),
        Scenario(name: "overlap", title: "New dictation while the previous one transcribes: both typed, in order, once", run: overlap),
        Scenario(name: "history-25", title: "25 dictations keep 25 rows, at most 20 recordings plus retryable ones, week total adds up", run: history25),
        Scenario(name: "speaking-speed", title: "A hands-free dictation left open in silence counts only the time spoken", run: speakingSpeed),
        Scenario(name: "burst-three", title: "Dictate 1, 2, then hold for 3 while 1 and 2 are typed: 1, 2, 3 once each, clipboard restored", run: burstThree),
        Scenario(name: "esc-during-hold", title: "Esc while holding fn with an earlier dictation transcribing: nothing cancelled", run: escDuringHold),
        Scenario(name: "esc-handsfree-busy", title: "Esc on hands-free with an earlier one transcribing: earlier typed, Undo brings back the cancelled", run: escHandsFreeBusy),
        Scenario(name: "esc-two-transcribing", title: "Esc with two transcribing: one Undo brings both back in order", run: escTwoTranscribing),
        Scenario(name: "pill-click-busy", title: "Click on the pill while a dictation transcribes", run: pillClickBusy),
        Scenario(name: "fn-repress", title: "fn released and pressed again at once: two dictations, microphone closed after", run: fnRepress),
        Scenario(name: "tap-then-hold", title: "A tap immediately followed by a hold: one dictation, microphone closed after", run: tapThenHold),
        Scenario(name: "right-option-paste", title: "Right Option as the key: a paste does not end the next dictation's hold", run: rightOptionPaste),
        Scenario(name: "target-changed", title: "Another app in front when the result arrives: nothing typed there, clipboard + notice, row kept", run: targetChanged),
        Scenario(name: "click-into-field", title: "Start in app 2, switch to app 1 during the hold: typed into app 1, styled for app 1", run: clickIntoField),
        Scenario(name: "clipboard-user-copy", title: "User copies between two pastes of a burst: their copy is kept, both texts typed once", run: clipboardUserCopy),
        Scenario(name: "undo-card-vs-error", title: "Undo card up while an earlier dictation fails: card stays, Undo works, error shown after", run: undoCardVsError),
        Scenario(name: "history-timing", title: "Time spent in history code per dictation with 5,000 rows", run: historyTiming),
        Scenario(name: "polish-on", title: "Polish on with the model: polished text pasted, history records it", run: polishOn),
        Scenario(name: "polish-no-model", title: "Polish on without a model: today's text, no Polish note", run: polishNoModel),
        Scenario(name: "polish-late", title: "Polish past its deadline: the rule-cleaned text is pasted at the deadline", run: polishLate),
        Scenario(name: "timing", title: "fn release to paste, short sentence, 10 runs", run: timing),
    ]

    // MARK: Hold

    static func holdBasic(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset()
        let rowsBefore = c.history().count
        let r = c.dictate("fox-samantha", hold: 3.0)
        let fixture = c.fixtures["fox-samantha"]
        o.expect(Words.same(r.text, fixture.expected), "pasted \"\(r.text)\", expected \"\(fixture.expected)\"")
        o.expect(r.text.components(separatedBy: "fox").count == 2, "text pasted more than once: \"\(r.text)\"")
        Thread.sleep(forTimeInterval: 1.0)
        let events = c.link.events(since: r.mark)
        o.expect(events.filter { $0.name == "pasted" }.count == 1, "expected one paste, saw \(events.filter { $0.name == "pasted" }.count)")
        o.expect(events.first { $0.name == "recording_started" }?.string("mode") == "hold", "recording did not start in hold mode")
        o.expect(c.inOrder(events, ["recording_started", "recording_stopped", "audio_substituted", "history_written", "pasted"]),
                 "events out of order: \(c.names(events).joined(separator: ", "))")
        o.expect(events.first { $0.name == "pasted" }?.string("frontmost") == c.runnerBundleID, "pasted into another app")
        let rows = c.history()
        o.expect(rows.count == rowsBefore + 1, "history rows \(rowsBefore) -> \(rows.count)")
        if let row = rows.first(where: { Words.same($0["cleaned"] as? String ?? "", fixture.expected) }) {
            o.expect((row["app"] as? String) == c.runnerBundleID, "row's app is \(row["app"] ?? "nil")")
        } else {
            o.failures.append("no history row with the text")
        }
        o.expect(c.waitForState(3) { ($0["pill"] as? String) == "resting" }, "pill did not return to rest")
        if let latency = r.latency { o.note(String(format: "release to paste %.0f ms", latency * 1000)) }
        return o
    }

    static func holdVoices(_ c: Context) throws -> Outcome {
        var o = Outcome()
        for name in ["report-daniel", "trip-karen"] {
            try c.reset()
            let r = c.dictate(name, hold: 2.0)
            let f = c.fixtures[name]
            o.expect(Words.same(r.text, f.expected, optional: f.optional), "\(name): pasted \"\(r.text)\"")
        }
        return o
    }

    static func holdFillers(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset()
        let r = c.dictate("fillers-daniel", hold: 2.0)
        let f = c.fixtures["fillers-daniel"]
        o.expect(Words.same(r.text, f.expected, optional: f.optional), "pasted \"\(r.text)\", expected \"\(f.expected)\"")
        let words = Words.normalize(r.text)
        o.expect(!words.contains("um") && !words.contains("uh"), "a hesitation survived: \"\(r.text)\"")
        if words.contains("like") { o.note("\"like\" kept (only removed when set off by commas)") }
        if let row = c.history().first(where: { Words.same($0["cleaned"] as? String ?? "", r.text) }) {
            o.note("original: \(row["raw"] as? String ?? "")")
        }
        return o
    }

    static func tap(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset(substitute: "fox-samantha")
        _ = try c.link.command("resetHint")
        let rowsBefore = c.history().count
        let mark = c.link.mark()
        c.holdFn(0.1)
        Thread.sleep(forTimeInterval: 2.5)
        var events = c.link.events(since: mark)
        o.expect(events.contains { $0.name == "hold_tap" }, "the tap was not recognised as a tap")
        o.expect(!events.contains { $0.name == "pasted" } && Target.text.isEmpty, "something was pasted: \"\(Target.text)\"")
        o.expect(!events.contains { $0.name == "error_shown" }, "an error was shown")
        o.expect(!events.contains { $0.name == "transcribing_on" }, "the tap was transcribed")
        o.expect(events.contains { $0.name == "hint_shown" }, "no hint on the first tap")
        o.expect(c.history().count == rowsBefore, "a history row was written")
        // A second tap within the minute: no hint.
        Thread.sleep(forTimeInterval: 1.5)
        let mark2 = c.link.mark()
        c.holdFn(0.08)
        Thread.sleep(forTimeInterval: 2.0)
        events = c.link.events(since: mark2)
        o.expect(events.contains { $0.name == "hold_tap" }, "second tap not recognised")
        o.expect(!events.contains { $0.name == "hint_shown" }, "hint shown again within a minute")
        o.expect(Target.text.isEmpty, "second tap pasted \"\(Target.text)\"")
        return o
    }

    // MARK: Latch

    /// Starts a hold dictation, latches with Space after `gap` seconds (0 =
    /// fn and Space posted back to back), lets go of everything.
    static func latchGesture(_ c: Context, gap: TimeInterval, spaceRepeats: Int = 0) {
        Input.shared.fnDown()
        if gap > 0 { Thread.sleep(forTimeInterval: gap) }
        Input.shared.key(.space, down: true)
        for _ in 0..<spaceRepeats {
            Thread.sleep(forTimeInterval: 0.08)
            postSpaceRepeat()
        }
        Thread.sleep(forTimeInterval: 0.06)
        Input.shared.key(.space, down: false)
        Thread.sleep(forTimeInterval: 0.1)
        Input.shared.fnUp()
    }

    static func postSpaceRepeat() {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: 49, keyDown: true) else { return }
        e.flags = .maskSecondaryFn
        e.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        e.post(tap: .cghidEventTap)
    }

    static func latchCheck(_ c: Context, gap: TimeInterval, repeats: Int = 0, label: String) -> Outcome {
        var o = Outcome()
        do { try c.reset(substitute: "trip-karen") } catch { o.failures.append("\(error)"); return o }
        let mark = c.link.mark()
        latchGesture(c, gap: gap, spaceRepeats: repeats)
        Thread.sleep(forTimeInterval: 1.5)
        let s = c.link.state()
        o.expect(s["isRecording"] as? Bool == true, "\(label): not recording after letting go (\(s["status"] ?? ""))")
        o.expect((s["pill"] as? String) == "handsFree", "\(label): pill is \(s["pill"] ?? "?"), not handsFree")
        o.expect(Target.text.isEmpty, "\(label): typed \"\(Target.text.replacingOccurrences(of: " ", with: "␠"))\" into the app while latching")
        o.expect(c.link.events(since: mark).contains { $0.name == "hands_free" && $0.string("via") == "latch" },
                 "\(label): no latch event")
        let mark2 = c.link.mark()
        c.pressFn()
        let pasted = c.link.waitFor("pasted", since: mark2, timeout: 20)
        o.expect(pasted != nil, "\(label): one fn press did not finish")
        let text = Target.waitForText(timeout: 3)
        let f = c.fixtures["trip-karen"]
        o.expect(Words.same(text, f.expected), "\(label): pasted \"\(text)\"")
        o.expect(!text.hasPrefix(" "), "\(label): a space leaked before the text: \"\(text)\"")
        return o
    }

    static func latch(_ c: Context) throws -> Outcome { latchCheck(c, gap: 0.8, label: "latch") }

    static func latchSameTurn(_ c: Context) throws -> Outcome {
        var o = Outcome()
        for attempt in 1...3 {
            let r = latchCheck(c, gap: 0, label: "attempt \(attempt)")
            o.failures += r.failures
        }
        return o
    }

    static func latchSpaceHeld(_ c: Context) throws -> Outcome { latchCheck(c, gap: 0.6, repeats: 8, label: "held Space") }

    static func latchEnds(_ c: Context) throws -> Outcome {
        var o = Outcome()
        // Toggle shortcut (fn + Command) finishes a latched dictation.
        try c.reset(substitute: "short-samantha")
        latchGesture(c, gap: 0.6)
        Thread.sleep(forTimeInterval: 1.0)
        var mark = c.link.mark()
        Input.shared.modifier(.command, down: true)
        Input.shared.modifier(.fn, down: true)
        Thread.sleep(forTimeInterval: 0.12)
        Input.shared.modifier(.fn, down: false)
        Input.shared.modifier(.command, down: false)
        o.expect(c.link.waitFor("pasted", since: mark, timeout: 20) != nil, "fn + Command did not finish a latched dictation")
        o.expect(Words.same(Target.waitForText(timeout: 3), c.fixtures["short-samantha"].expected), "toggle: wrong text \"\(Target.text)\"")
        // Stop button.
        try c.reset(substitute: "short-samantha")
        latchGesture(c, gap: 0.6)
        Thread.sleep(forTimeInterval: 1.0)
        mark = c.link.mark()
        try c.clickHandsFreeButton("stopCenter", press: 0.08)
        o.expect(c.link.waitFor("pasted", since: mark, timeout: 20) != nil, "the stop button did not finish a latched dictation")
        // Esc cancels (and offers Undo, which is left to run out).
        try c.reset(substitute: "short-samantha")
        latchGesture(c, gap: 0.6)
        Thread.sleep(forTimeInterval: 1.5)
        mark = c.link.mark()
        Input.shared.tap(.escape)
        o.expect(c.link.waitFor("cancelled", since: mark, timeout: 3) != nil, "Esc did not cancel a latched dictation")
        o.expect(c.waitForState(3) { $0["isRecording"] as? Bool == false }, "still recording after Esc")
        Thread.sleep(forTimeInterval: 0.5)
        o.expect(Target.text.isEmpty, "Esc typed \"\(Target.text)\"")
        _ = c.link.waitFor("undo_discarded", since: mark, timeout: 8)
        return o
    }

    static func spacePassthrough(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset()
        Input.shared.tap(.space)
        Thread.sleep(forTimeInterval: 0.4)
        o.expect(Target.text == " ", "Space without fn typed \"\(Target.text)\" (expected one space)")
        // While hands-free, Space reaches the app.
        try c.reset(substitute: "short-samantha")
        latchGesture(c, gap: 0.6)
        Thread.sleep(forTimeInterval: 0.8)
        Input.shared.tap(.space)
        Thread.sleep(forTimeInterval: 0.4)
        o.expect(Target.text == " ", "Space while hands-free typed \"\(Target.text)\" (expected one space)")
        let mark = c.link.mark()
        c.pressFn()
        o.expect(c.link.waitFor("pasted", since: mark, timeout: 20) != nil, "fn did not finish")
        let text = Target.waitForText(timeout: 3)
        o.expect(Words.same(text, c.fixtures["short-samantha"].expected), "pasted \"\(text)\"")
        return o
    }

    static func toggleShortcut(_ c: Context) throws -> Outcome {
        var o = Outcome()
        for order in ["fn first", "Command first"] {
            try c.reset(substitute: "short-samantha")
            let mark = c.link.mark()
            Input.shared.modifier(.command, down: true)
            Thread.sleep(forTimeInterval: 0.05)
            Input.shared.modifier(.fn, down: true)
            Thread.sleep(forTimeInterval: 0.3)
            if order == "fn first" {
                Input.shared.modifier(.fn, down: false)
                Thread.sleep(forTimeInterval: 0.1)
                Input.shared.modifier(.command, down: false)
            } else {
                Input.shared.modifier(.command, down: false)
                Thread.sleep(forTimeInterval: 0.1)
                Input.shared.modifier(.fn, down: false)
            }
            Thread.sleep(forTimeInterval: 1.2)
            let s = c.link.state()
            o.expect(s["isRecording"] as? Bool == true, "\(order): stopped listening after letting go")
            o.expect(c.link.events(since: mark).first { $0.name == "recording_started" }?.string("mode") == "toggle",
                     "\(order): did not start hands-free")
            let mark2 = c.link.mark()
            c.pressFn()
            o.expect(c.link.waitFor("pasted", since: mark2, timeout: 20) != nil, "\(order): one fn press did not finish")
            o.expect(Words.same(Target.waitForText(timeout: 3), c.fixtures["short-samantha"].expected), "\(order): wrong text \"\(Target.text)\"")
        }
        return o
    }

    // MARK: Pill clicks

    static func pillGeometryCheck(_ c: Context, _ o: inout Outcome) {
        guard let g = try? c.pill(), let reported = g.rect("panel") else {
            o.failures.append("no pill geometry"); return
        }
        if let listed = c.pillWindowFromWindowServer() {
            o.expect(abs(listed.minX - reported.minX) < 2 && abs(listed.minY - reported.minY) < 2,
                     "pill window at \(listed) but the app reports \(reported)")
        } else {
            o.failures.append("the pill window is not in the window list")
        }
    }

    static func pillClickStop(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset(substitute: "report-daniel")
        pillGeometryCheck(c, &o)
        let mark = c.link.mark()
        try c.clickRestingPill()
        o.expect(c.link.waitFor("recording_started", since: mark, timeout: 3) { $0.string("mode") == "toggle" } != nil,
                 "a click on the resting pill did not start hands-free")
        Thread.sleep(forTimeInterval: 1.5)
        let mark2 = c.link.mark()
        try c.clickHandsFreeButton("stopCenter", press: 0.08)
        o.expect(c.link.waitFor("pasted", since: mark2, timeout: 20) != nil, "the stop button did not finish")
        o.expect(Words.same(Target.waitForText(timeout: 3), c.fixtures["report-daniel"].expected), "wrong text \"\(Target.text)\"")
        // Fast click on stop.
        try c.reset(substitute: "short-samantha")
        try c.clickRestingPill()
        Thread.sleep(forTimeInterval: 1.5)
        let mark3 = c.link.mark()
        try c.clickHandsFreeButton("stopCenter", press: 0.03)
        o.expect(c.link.waitFor("pasted", since: mark3, timeout: 20) != nil, "a fast click on stop was missed")
        return o
    }

    static func pillClickFn(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset(substitute: "short-samantha")
        try c.clickRestingPill()
        o.expect(c.waitForState(3) { $0["isRecording"] as? Bool == true }, "click did not start")
        Thread.sleep(forTimeInterval: 1.2)
        let mark = c.link.mark()
        c.pressFn()
        o.expect(c.link.waitFor("pasted", since: mark, timeout: 20) != nil, "one fn press did not finish a pill-click dictation")
        return o
    }

    static func pillClickToggle(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset(substitute: "short-samantha")
        try c.clickRestingPill()
        o.expect(c.waitForState(3) { $0["isRecording"] as? Bool == true }, "click did not start")
        Thread.sleep(forTimeInterval: 1.2)
        let mark = c.link.mark()
        Input.shared.modifier(.command, down: true)
        Input.shared.modifier(.fn, down: true)
        Thread.sleep(forTimeInterval: 0.12)
        Input.shared.modifier(.fn, down: false)
        Input.shared.modifier(.command, down: false)
        let first = c.link.waitFor("pasted", since: mark, timeout: 8)
        o.expect(first != nil, "one fn + Command press did not finish a pill-click dictation")
        if first == nil {
            // Second press, to report what it takes.
            Input.shared.modifier(.command, down: true)
            Input.shared.modifier(.fn, down: true)
            Thread.sleep(forTimeInterval: 0.12)
            Input.shared.modifier(.fn, down: false)
            Input.shared.modifier(.command, down: false)
            if c.link.waitFor("pasted", since: mark, timeout: 15) != nil { o.note("a second press finished it") }
        }
        return o
    }

    // MARK: Cancel and Undo

    /// Starts hands-free by clicking the pill, lets it run `seconds`.
    static func startHandsFree(_ c: Context, seconds: TimeInterval) throws {
        try c.clickRestingPill()
        _ = c.waitForState(3) { $0["isRecording"] as? Bool == true }
        Thread.sleep(forTimeInterval: seconds)
    }

    static func cancelEscUndo(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset(substitute: "report-daniel")
        let rowsBefore = c.history().count
        try startHandsFree(c, seconds: 2.0)
        let mark = c.link.mark()
        Input.shared.tap(.escape)
        let offered = c.link.waitFor("undo_offered", since: mark, timeout: 3)
        o.expect(offered != nil, "no Undo offered after Esc")
        o.expect(c.link.waitFor("notice_shown", since: mark, timeout: 2) { $0.string("title") == "Dictation cancelled" && $0.string("action") == "Undo" } != nil,
                 "no \"Dictation cancelled / Undo\" card")
        o.expect(c.history().count == rowsBefore, "a row was written before Undo")
        try c.clickNotice("noticeAction", press: 0.08)
        o.expect(c.link.waitFor("undo_taken", since: mark, timeout: 2) != nil, "the Undo click was not taken")
        o.expect(c.link.waitFor("pasted", since: mark, timeout: 20) != nil, "Undo pasted nothing")
        o.expect(Words.same(Target.waitForText(timeout: 3), c.fixtures["report-daniel"].expected), "Undo pasted \"\(Target.text)\"")
        o.expect(c.history().count == rowsBefore + 1, "Undo did not write one row")
        return o
    }

    static func cancelXUndoFast(_ c: Context) throws -> Outcome {
        var o = Outcome()
        var misses = 0
        for attempt in 1...3 {
            try c.reset(substitute: "short-samantha")
            try startHandsFree(c, seconds: 1.6)
            let mark = c.link.mark()
            try c.clickHandsFreeButton("cancelCenter", press: 0.03)
            guard c.link.waitFor("cancelled", since: mark, timeout: 2) != nil else {
                misses += 1
                o.failures.append("attempt \(attempt): a fast click on X was missed")
                c.pressFn()
                _ = c.link.waitFor("pasted", since: mark, timeout: 15)
                continue
            }
            o.expect(c.link.waitFor("undo_offered", since: mark, timeout: 3) != nil, "attempt \(attempt): no Undo offered after X")
            try c.clickNotice("noticeAction", press: 0.03)
            if c.link.waitFor("undo_taken", since: mark, timeout: 2) == nil {
                o.failures.append("attempt \(attempt): a fast click on Undo was missed")
                _ = c.link.waitFor("undo_discarded", since: mark, timeout: 8)
                continue
            }
            o.expect(c.link.waitFor("pasted", since: mark, timeout: 20) != nil, "attempt \(attempt): Undo pasted nothing")
        }
        if misses == 0 { o.note("3 of 3 fast X clicks and fast Undo clicks landed") }
        return o
    }

    static func cancelExpire(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset(substitute: "short-samantha")
        let rowsBefore = c.history().count
        try startHandsFree(c, seconds: 1.6)
        let mark = c.link.mark()
        Input.shared.tap(.escape)
        guard let offered = c.link.waitFor("undo_offered", since: mark, timeout: 3) else {
            o.failures.append("no Undo offered"); return o
        }
        let file = offered.string("file")
        o.expect(FileManager.default.fileExists(atPath: file), "the kept recording is not on disk while offered")
        let discarded = c.link.waitFor("undo_discarded", since: mark, timeout: 8)
        o.expect(discarded != nil, "the offer did not run out")
        if let discarded, let t = offered.time as Double? {
            o.note(String(format: "card gone after %.1f s", discarded.time - t))
        }
        Thread.sleep(forTimeInterval: 0.5)
        o.expect(!FileManager.default.fileExists(atPath: file), "the recording was not deleted after the offer ran out")
        o.expect(Target.text.isEmpty, "something was pasted: \"\(Target.text)\"")
        o.expect(c.history().count == rowsBefore, "a history row was written")
        o.expect(c.waitForState(2) { ($0["notice"] as? String ?? "").isEmpty }, "the card is still up")
        return o
    }

    static func cancelCloseFast(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset(substitute: "short-samantha")
        let rowsBefore = c.history().count
        try startHandsFree(c, seconds: 1.6)
        let mark = c.link.mark()
        Input.shared.tap(.escape)
        guard let offered = c.link.waitFor("undo_offered", since: mark, timeout: 3) else {
            o.failures.append("no Undo offered"); return o
        }
        try c.clickNotice("noticeClose", press: 0.03)
        let discarded = c.link.waitFor("undo_discarded", since: mark, timeout: 1.5)
        o.expect(discarded != nil, "a fast click on the card's close was missed (the card ran out on its own or stayed)")
        Thread.sleep(forTimeInterval: 0.3)
        o.expect(!FileManager.default.fileExists(atPath: offered.string("file")), "recording not deleted")
        o.expect(c.history().count == rowsBefore, "a row was written")
        _ = c.link.waitFor("undo_discarded", since: mark, timeout: 6)
        return o
    }

    static func cancelShort(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset(substitute: nil)
        try c.clickRestingPill()
        _ = c.waitForState(3) { $0["isRecording"] as? Bool == true }
        Thread.sleep(forTimeInterval: 0.3)
        let mark = c.link.mark()
        Input.shared.tap(.escape)
        o.expect(c.link.waitFor("cancel_no_undo", since: mark, timeout: 3) != nil, "a short cancel did not just delete the recording")
        Thread.sleep(forTimeInterval: 0.8)
        o.expect(!c.link.events(since: mark).contains { $0.name == "notice_shown" }, "a card appeared for a cancel under 1 s")
        return o
    }

    static func escTranscribing(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset(substitute: "long-daniel")
        let rowsBefore = c.history().count
        let mark = c.link.mark()
        c.holdFn(1.5)
        guard c.link.waitFor("transcribing_on", since: mark, timeout: 3) != nil else {
            o.failures.append("never started transcribing"); return o
        }
        Thread.sleep(forTimeInterval: 0.3)
        Input.shared.tap(.escape)
        o.expect(c.link.waitFor("cancelled", since: mark, timeout: 2) { $0.string("while") == "transcribing" } != nil,
                 "Esc did not cancel the transcription (it may have finished first)")
        o.expect(c.link.waitFor("undo_offered", since: mark, timeout: 3) != nil, "no Undo offered after Esc while transcribing")
        Thread.sleep(forTimeInterval: 0.3)
        o.expect(Target.text.isEmpty, "the cancelled transcription was pasted anyway: \"\(Target.text.prefix(40))\"")
        try c.clickNotice("noticeAction", press: 0.08)
        o.expect(c.link.waitFor("pasted", since: mark, timeout: 40) != nil, "Undo pasted nothing")
        let text = Target.waitForText(timeout: 5, settle: 0.8)
        let reference = Words.normalize(c.fixtures["long-daniel"].expected)
        let errors = Words.errors(reference: reference, hypothesis: Words.normalize(text))
        let wer = Double(errors) / Double(reference.count)
        o.expect(wer < 0.08, String(format: "long dictation word error rate %.1f%%", wer * 100))
        o.note(String(format: "long dictation (%.0f s): WER %.1f%%", Fixtures.seconds(of: c.fixtures["long-daniel"].url), wer * 100))
        o.expect(c.history().count == rowsBefore + 1, "expected one new row")
        let pastes = c.link.events(since: mark).filter { $0.name == "pasted" }.count
        o.expect(pastes == 1, "pasted \(pastes) times")
        return o
    }

    // MARK: Nothing heard and Retry

    static func silenceRetry(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset(substitute: "silence-4s")
        let mark = c.link.mark()
        c.holdFn(1.2)
        let written = c.link.waitFor("history_written", since: mark, timeout: 15)
        o.expect(written != nil, "no history row for a silent dictation")
        Thread.sleep(forTimeInterval: 0.5)
        o.expect(Target.text.isEmpty, "silence pasted \"\(Target.text)\"")
        o.expect(!c.link.events(since: mark).contains { $0.name == "error_shown" }, "an error was shown for silence")
        guard let id = written?.string("id") else { return o }
        o.expect(written?.string("status") == "Nothing heard", "row status is \(written?.string("status") ?? "")")
        let entries = ((try? c.link.command("entries"))?["entries"] as? [[String: Any]]) ?? []
        let entry = entries.first { $0["id"] as? String == id }
        o.expect(entry != nil, "the Nothing heard row is not shown in the window's list")
        o.expect((entry?["status"] as? String) == "nothingHeard", "row shows as \(entry?["status"] ?? "nil")")
        o.expect(entry?["canRetry"] as? Bool == true, "row offers no Retry")
        // Retry with speech in the recording's place.
        c.link.substitute(c.fixtures["trip-karen"].url)
        let mark2 = c.link.mark()
        let reply = try c.link.command("retry", ["id": id], timeout: 30)
        o.expect(reply["result"] as? String == "transcribed", "Retry gave \(reply["result"] ?? "nil")")
        let updated = c.link.waitFor("history_updated", since: mark2, timeout: 5) { $0.string("id") == id }
        o.expect(updated != nil, "the row was not updated")
        o.expect(Words.same(updated?.string("cleaned") ?? "", c.fixtures["trip-karen"].expected),
                 "the row now reads \"\(updated?.string("cleaned") ?? "")\"")
        Thread.sleep(forTimeInterval: 0.5)
        o.expect(!c.link.events(since: mark2).contains { $0.name == "pasted" } && Target.text.isEmpty, "Retry pasted text")
        let after = ((try? c.link.command("entries"))?["entries"] as? [[String: Any]]) ?? []
        o.expect((after.first { $0["id"] as? String == id }?["status"] as? String) == "normal", "the row is not a normal entry after Retry")
        c.link.substitute(nil)
        return o
    }

    static func roomNoise(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset(substitute: "roomnoise-4s")
        let mark = c.link.mark()
        c.holdFn(1.2)
        let written = c.link.waitFor("history_written", since: mark, timeout: 15)
        Thread.sleep(forTimeInterval: 0.5)
        o.expect(Target.text.isEmpty, "room noise pasted \"\(Target.text)\"")
        o.expect(written?.string("status") == "Nothing heard", "room noise row status \(written?.string("status") ?? "none")")
        return o
    }

    // MARK: Replacements and style

    static func replacement(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset()
        try c.link.command("clearReplacements")
        let added = try c.link.command("addReplacement", ["heard": "blue harbor", "written": "BlueHarbor-9"])
        o.expect((added["result"] as? String ?? "").hasPrefix("added"), "adding the replacement gave \(added["result"] ?? "")")
        try c.link.command("setStyle", ["kind": "other", "style": "veryCasual"])
        let r = c.dictate("replace-samantha", hold: 2.0)
        o.expect(r.text.contains("BlueHarbor-9's"), "pasted \"\(r.text)\" (no \"BlueHarbor-9's\")")
        o.expect(Words.same(r.text, c.fixtures["replace-samantha"].expected), "words differ: \"\(r.text)\"")
        o.note("very casual: \"\(r.text)\"")
        try c.link.command("setStyle", ["kind": "other", "style": "formal"])
        try c.link.command("clearReplacements")
        return o
    }

    static func styles(_ c: Context) throws -> Outcome {
        var o = Outcome()
        var texts: [String: String] = [:]
        for style in ["formal", "casual", "veryCasual"] {
            try c.reset()
            try c.link.command("setStyle", ["kind": "other", "style": style])
            let r = c.dictate("lunch-karen", hold: 2.0)
            texts[style] = r.text.trimmingCharacters(in: .whitespaces)
            o.note("\(style): \"\(texts[style]!)\"")
            o.expect(Words.same(r.text, c.fixtures["lunch-karen"].expected, optional: c.fixtures["lunch-karen"].optional),
                     "\(style): words differ \"\(r.text)\"")
        }
        try c.link.command("setStyle", ["kind": "other", "style": "formal"])
        let formal = texts["formal"] ?? "", casual = texts["casual"] ?? "", very = texts["veryCasual"] ?? ""
        o.expect(formal.hasPrefix("Hey,") && formal.hasSuffix("."), "formal should keep \"Hey,\" and the final full stop")
        o.expect(casual.hasPrefix("Hey ") && !casual.hasSuffix(".") && casual.contains("?"),
                 "casual should drop the opener comma and final full stop, keep the question mark")
        o.expect(very.hasPrefix("hey ") && very.contains("? let's") && !very.hasSuffix("."),
                 "very casual should lower sentence starts as well")
        return o
    }

    // MARK: Paste last

    static func pasteLast(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset()
        let set = try c.link.command("setPasteLast", ["keys": ["⌃", "⌥", "V"]])
        o.expect((set["shortcut"] as? [String]) == ["⌃", "⌥", "V"], "shortcut set to \(set["shortcut"] ?? "nil")")
        let r = c.dictate("short-samantha", hold: 1.5)
        o.expect(Words.same(r.text, c.fixtures["short-samantha"].expected), "dictation pasted \"\(r.text)\"")
        try c.reset()
        let mark = c.link.mark()
        Input.shared.modifier(.control, down: true)
        Input.shared.modifier(.option, down: true)
        Thread.sleep(forTimeInterval: 0.05)
        Input.shared.tap(.v, hold: 0.06)
        Thread.sleep(forTimeInterval: 0.05)
        Input.shared.modifier(.option, down: false)
        Input.shared.modifier(.control, down: false)
        o.expect(c.link.waitFor("pasted", since: mark, timeout: 5) != nil, "the paste-last shortcut pasted nothing")
        let again = Target.waitForText(timeout: 3)
        o.expect(Words.same(again, c.fixtures["short-samantha"].expected), "pasted again \"\(again)\"")
        o.expect(!again.contains("√") && !again.lowercased().hasPrefix("v"), "the shortcut's own key reached the app: \"\(again)\"")
        try c.link.command("clearPasteLast")
        return o
    }

    // MARK: Level meter

    static func levelMeter(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset()
        var mark = c.link.mark()
        // Opening Settings, even at Microphone, must never open the microphone:
        // on a Bluetooth headset that alone switches it to call mode.
        try c.link.command("showSettings", ["section": "microphone"])
        o.expect(c.link.waitFor("meter_started", since: mark, timeout: 2.5) == nil, "opening Settings started the meter")
        o.expect(c.link.state()["meterRunning"] as? Bool != true, "meter running with Settings merely open")
        // Test (what the button calls) opens it.
        mark = c.link.mark()
        try c.link.command("startMeter")
        o.expect(c.link.waitFor("meter_started", since: mark, timeout: 4) != nil, "starting a test did not start the meter")
        // The input device takes a moment to deliver its first buffers.
        Thread.sleep(forTimeInterval: 1.0)
        let b0 = (c.link.state()["meterBuffers"] as? NSNumber)?.intValue ?? 0
        Thread.sleep(forTimeInterval: 1.0)
        let b1 = (c.link.state()["meterBuffers"] as? NSNumber)?.intValue ?? 0
        o.expect(b1 - b0 >= 5, "the meter is not receiving audio (\(b1 - b0) updates in 1 s)")
        o.note("meter updates per second while open: \(b1 - b0)")
        // A dictation takes the microphone and gives it back.
        guard Target.focus() else { o.failures.append("could not focus the target"); return o }
        Target.clear()
        mark = c.link.mark()
        let r = c.dictate("short-samantha", hold: 1.5)
        o.expect(Words.same(r.text, c.fixtures["short-samantha"].expected), "dictation with the meter open pasted \"\(r.text)\"")
        let events = c.link.events(since: mark)
        if let started = events.firstIndex(where: { $0.name == "recording_started" }) {
            let stoppedBefore = events[..<started].contains { $0.name == "meter_stopped" }
            o.expect(stoppedBefore, "the meter did not let go of the microphone before recording")
        }
        guard let recordingOff = c.link.waitFor("recording_off", since: mark, timeout: 10) else {
            o.failures.append("no recording_off"); return o
        }
        let resumed = c.link.waitFor("meter_started", since: mark, timeout: 4) { $0.time > recordingOff.time }
        o.expect(resumed != nil, "the meter did not resume after the dictation")
        if let resumed {
            let delay = resumed.time - recordingOff.time
            o.note(String(format: "meter resumed %.2f s after recording stopped", delay))
            o.expect(delay < 1.2, String(format: "meter resumed only after %.2f s", delay))
        }
        Thread.sleep(forTimeInterval: 0.6)
        let b2 = (c.link.state()["meterBuffers"] as? NSNumber)?.intValue ?? 0
        Thread.sleep(forTimeInterval: 1.0)
        let b3 = (c.link.state()["meterBuffers"] as? NSNumber)?.intValue ?? 0
        o.expect(b3 - b2 >= 5, "the meter is not receiving audio after the dictation (\(b3 - b2) updates in 1 s)")
        mark = c.link.mark()
        try c.link.command("stopMeter")
        o.expect(c.link.waitFor("meter_stopped", since: mark, timeout: 3) != nil, "stopping the test did not stop the meter")
        Thread.sleep(forTimeInterval: 0.5)
        o.expect(c.link.state()["meterRunning"] as? Bool == false, "meter still running after the test")
        try c.link.command("closeSettings")
        return o
    }

    // MARK: Bursts and overlap

    static func tenFast(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset()
        let mark = c.link.mark()
        var expected: [String] = []
        for i in 0..<10 {
            let name = "burst-\(i)"
            expected.append(c.fixtures[name].expected)
            c.link.substitute(c.fixtures[name].url)
            let before = c.link.mark()
            Input.shared.fnDown()
            Thread.sleep(forTimeInterval: 0.7)
            Input.shared.fnUp()
            // As fast as the app allows: the next one starts as soon as this one is typed.
            if c.link.waitFor("pasted", since: before, timeout: 20) == nil {
                o.failures.append("dictation \(i + 1) was not pasted")
            }
        }
        Thread.sleep(forTimeInterval: 1.0)
        let pasted = c.link.events(since: mark).filter { $0.name == "pasted" }
        o.expect(pasted.count == 10, "\(pasted.count) pastes for 10 dictations")
        let text = Target.text
        let joined = expected.joined(separator: " ")
        o.expect(Words.same(text, joined, optional: c.fixtures["burst-0"].optional),
                 "the ten texts differ: \"\(text)\"")
        o.expect(c.waitForState(3) { ($0["pill"] as? String) == "resting" && $0["isRecording"] as? Bool == false && $0["isTranscribing"] as? Bool == false },
                 "not back at rest: \(c.link.state())")
        return o
    }

    static func overlap(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset(substitute: "long-daniel")
        let mark = c.link.mark()
        c.holdFn(1.2)
        guard c.link.waitFor("transcribing_on", since: mark, timeout: 3) != nil else {
            o.failures.append("first dictation never transcribed"); return o
        }
        // While the long one transcribes, start a second dictation.
        Thread.sleep(forTimeInterval: 0.2)
        c.link.substitute(c.fixtures["short-samantha"].url)
        let mark2 = c.link.mark()
        Input.shared.fnDown()
        Thread.sleep(forTimeInterval: 1.5)
        let secondStarted = c.link.events(since: mark2).contains { $0.name == "recording_started" }
        Input.shared.fnUp()
        _ = c.link.waitFor("pasted", since: mark, timeout: 40)
        Thread.sleep(forTimeInterval: 4)
        let pastes = c.link.events(since: mark).filter { $0.name == "pasted" }
        let text = Target.text
        let long = Words.normalize(c.fixtures["long-daniel"].expected)
        let short = Words.normalize(c.fixtures["short-samantha"].expected)
        let words = Words.normalize(text)
        o.note("second dictation started while transcribing: \(secondStarted)")
        o.note("pastes: \(pastes.count)")
        o.expect(secondStarted, "pressing fn while the first dictation transcribed did not start a second one (its words were dropped)")
        o.expect(pastes.count == 2, "expected two pastes, saw \(pastes.count)")
        let longErrors = Words.errors(reference: long, hypothesis: Array(words.prefix(long.count)))
        o.expect(Double(longErrors) / Double(long.count) < 0.08, "the first dictation was not typed first and whole")
        o.expect(Array(words.suffix(short.count)) == short, "the second dictation was not typed last: \"\(text.suffix(60))\"")
        return o
    }

    static func history25(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset()
        try c.link.command("deleteAllHistory")
        var expectedWords = 0
        var silentRow: String?
        for i in 0..<26 {
            if i == 2 {
                // One silent dictation among the oldest: it can be retried, so it keeps its audio.
                c.link.substitute(c.fixtures["silence-4s"].url)
                let mark = c.link.mark()
                c.holdFn(1.0)
                silentRow = c.link.waitFor("history_written", since: mark, timeout: 15)?.string("audio")
                continue
            }
            Target.clear()
            let r = c.dictate("burst-\(i % 10)", hold: 0.7)
            expectedWords += Words.normalize(r.text).count
        }
        Thread.sleep(forTimeInterval: 1)
        let rows = c.history()
        o.expect(rows.count == 26, "\(rows.count) history rows after 26 dictations (25 with text, 1 silent)")
        let audioDir = c.audioDirectory
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: audioDir.path)) ?? []).filter { $0.hasSuffix(".wav") }
        o.expect(files.count <= 21, "\(files.count) recordings kept (at most 20 newest plus 1 retryable)")
        o.expect(files.count >= 21, "only \(files.count) recordings kept; the newest 20 and the retryable one should stay")
        if let silentRow, !silentRow.isEmpty {
            o.expect(files.contains(silentRow), "the retryable silent row lost its recording")
        }
        let withAudio = rows.filter { !($0["audio"] as? String ?? "").isEmpty }.count
        o.expect(withAudio == files.count, "\(withAudio) rows name a recording, \(files.count) files exist")
        let stats = (try? c.link.command("weekStats")) ?? [:]
        let words = (stats["words"] as? NSNumber)?.intValue ?? -1
        o.expect(words == expectedWords, "week total \(words) words, the 25 dictations have \(expectedWords)")
        o.expect((stats["count"] as? NSNumber)?.intValue == 25, "week count \(stats["count"] ?? "nil")")
        o.note("week: \(words) words, \(stats["wpm"] ?? "?") wpm, \(files.count) recordings on disk")
        return o
    }

    static func speakingSpeed(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset(substitute: "short-then-silence")
        try c.link.command("deleteAllHistory")
        try c.clickRestingPill()
        _ = c.waitForState(3) { $0["isRecording"] as? Bool == true }
        Thread.sleep(forTimeInterval: 1.0)
        let mark = c.link.mark()
        try c.clickHandsFreeButton("stopCenter", press: 0.08)
        guard let row = c.link.waitFor("history_written", since: mark, timeout: 20) else {
            o.failures.append("no row"); return o
        }
        let timings = row.string("timings")
        o.note("row timings: \(timings.components(separatedBy: " · ").prefix(2).joined(separator: " · "))")
        o.expect(timings.contains("speech "), "the row does not record the time spoken")
        let stats = (try? c.link.command("weekStats")) ?? [:]
        let wpm = (stats["wpm"] as? NSNumber)?.intValue ?? -1
        // The synthetic voice says these 7 words in about 1.6 s (about 270 wpm).
        o.expect((90...330).contains(wpm), "average speed \(wpm) wpm for a 7-word sentence followed by 40 s of silence")
        o.note("average speed \(wpm) wpm (recording length alone would give about 10)")
        return o
    }

    // MARK: Several dictations in flight

    /// Holds fn for `seconds` with `fixture` in the recording's place, lets go,
    /// and returns once the recorder has finished that file (so the next
    /// fixture can be set without racing it).
    static func dictateAndRelease(_ c: Context, _ fixture: String, hold seconds: TimeInterval,
                                  key: Input.Key = .fn) {
        c.link.substitute(c.fixtures[fixture].url)
        let mark = c.link.mark()
        Input.shared.modifier(key, down: true)
        Thread.sleep(forTimeInterval: seconds)
        Input.shared.modifier(key, down: false)
        _ = c.link.waitFor("audio_substituted", since: mark, timeout: 3)
    }

    static func expectSequence(_ o: inout Outcome, _ text: String, _ c: Context, _ names: [String]) {
        var words = Words.normalize(text)
        for name in names {
            let expected = Words.normalize(c.fixtures[name].expected)
            let head = Array(words.prefix(expected.count))
            let errors = Words.errors(reference: expected, hypothesis: head)
            o.expect(Double(errors) / Double(max(1, expected.count)) < 0.08,
                     "\(name) is not next in the text (got \"\(head.prefix(8).joined(separator: " "))...\")")
            words.removeFirst(min(expected.count, words.count))
        }
        o.expect(words.isEmpty, "extra text after the expected dictations: \"\(words.joined(separator: " "))\"")
    }

    static func setClipboard(_ text: String) {
        Target.onMain {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    static var clipboard: String { Target.onMain { NSPasteboard.general.string(forType: .string) ?? "" } }

    static func burstThree(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset()
        let known = "acceptance clipboard \(UUID().uuidString)"
        setClipboard(known)
        let mark = c.link.mark()
        dictateAndRelease(c, "report-daniel", hold: 1.0)
        dictateAndRelease(c, "trip-karen", hold: 1.0)
        // Hold for dictation 3 while 1 and 2 are typed.
        c.link.substitute(c.fixtures["fox-samantha"].url)
        Input.shared.fnDown()
        Thread.sleep(forTimeInterval: 3.5)
        let pastedWhileHolding = c.link.events(since: mark).filter { $0.name == "pasted" }.count
        Input.shared.fnUp()
        _ = c.link.waitFor("pasted", since: mark, timeout: 20) { $0.string("text").contains("fox") }
        Thread.sleep(forTimeInterval: 2.5)
        let pastes = c.link.events(since: mark).filter { $0.name == "pasted" }
        o.note("pasted while fn was held for dictation 3: \(pastedWhileHolding)")
        o.expect(pastes.count == 3, "\(pastes.count) pastes for 3 dictations")
        expectSequence(&o, Target.text, c, ["report-daniel", "trip-karen", "fox-samantha"])
        o.expect(clipboard == known, "the clipboard holds \"\(clipboard.prefix(60))\" instead of what it held before the burst")
        return o
    }

    static func escDuringHold(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset()
        let mark = c.link.mark()
        dictateAndRelease(c, "longer-mix", hold: 1.0)
        c.link.substitute(c.fixtures["trip-karen"].url)
        Input.shared.fnDown()
        Thread.sleep(forTimeInterval: 0.8)
        let busy = c.link.state()["isTranscribing"] as? Bool == true
        Input.shared.tap(.escape)
        Thread.sleep(forTimeInterval: 1.0)
        let stillRecording = c.link.state()["isRecording"] as? Bool == true
        Input.shared.fnUp()
        _ = c.link.waitFor("pasted", since: mark, timeout: 40) { $0.string("text").contains("mountains") }
        Thread.sleep(forTimeInterval: 1.0)
        o.expect(busy, "the first dictation had already finished when Esc was pressed (test did not overlap)")
        o.expect(!c.link.events(since: mark).contains { $0.name == "cancelled" }, "Esc during a hold cancelled something")
        o.expect(stillRecording, "the held dictation stopped after Esc")
        expectSequence(&o, Target.text, c, ["longer-mix", "trip-karen"])
        return o
    }

    static func escHandsFreeBusy(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset()
        let mark = c.link.mark()
        dictateAndRelease(c, "longer-mix", hold: 1.0)
        c.link.substitute(c.fixtures["trip-karen"].url)
        latchGesture(c, gap: 0.35)
        Thread.sleep(forTimeInterval: 0.5)
        let busy = c.link.state()["isTranscribing"] as? Bool == true
        Input.shared.tap(.escape)
        o.expect(c.link.waitFor("cancelled", since: mark, timeout: 2) { $0.string("while") == "recording" } != nil,
                 "Esc did not cancel the hands-free recording")
        o.expect(c.link.waitFor("undo_offered", since: mark, timeout: 3) != nil, "no Undo for the cancelled recording")
        o.expect(!c.link.events(since: mark).contains { $0.name == "cancelled" && $0.string("while") == "transcribing" },
                 "Esc also cancelled the dictation that was transcribing")
        // The card sits on top of the pill, so it moves down when the pill
        // shrinks back to rest (here: when the earlier dictation is typed). A
        // click that lands as it moves is tried once more, as a person would.
        try c.clickNotice("noticeAction", press: 0.08)
        if c.link.waitFor("undo_taken", since: mark, timeout: 1.0) == nil {
            o.note("the first click on Undo missed: the card moved as the pill went to rest")
            try c.clickNotice("noticeAction", press: 0.08)
        }
        o.expect(c.link.waitFor("undo_taken", since: mark, timeout: 1.5) != nil, "Undo was not taken")
        _ = c.link.waitFor("pasted", since: mark, timeout: 40) { $0.string("text").contains("mountains") }
        Thread.sleep(forTimeInterval: 1.0)
        o.expect(busy, "the first dictation had already finished (test did not overlap)")
        expectSequence(&o, Target.text, c, ["longer-mix", "trip-karen"])
        return o
    }

    static func escTwoTranscribing(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset()
        let rowsBefore = c.history().count
        let mark = c.link.mark()
        dictateAndRelease(c, "longer-mix", hold: 1.0)
        dictateAndRelease(c, "long-karen", hold: 0.6)
        Input.shared.tap(.escape)
        let offered = c.link.waitFor("undo_offered", since: mark, timeout: 3)
        o.expect(offered != nil, "no Undo offered")
        let files = offered.flatMap { ($0.fields["files"] as? NSNumber)?.intValue } ?? 0
        o.expect(files == 2, "the Undo holds \(files) recordings, expected 2")
        Thread.sleep(forTimeInterval: 0.3)
        o.expect(Target.text.isEmpty, "something was typed after Esc: \"\(Target.text.prefix(40))\"")
        try c.clickNotice("noticeAction", press: 0.08)
        // Two pastes (longer-mix also ends with the garden text, so count them).
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline, c.link.events(since: mark).filter({ $0.name == "pasted" }).count < 2 {
            Thread.sleep(forTimeInterval: 0.1)
        }
        Thread.sleep(forTimeInterval: 1.0)
        expectSequence(&o, Target.text, c, ["longer-mix", "long-karen"])
        o.expect(c.history().count == rowsBefore + 2, "expected two new rows, have \(c.history().count - rowsBefore)")
        return o
    }

    static func pillClickBusy(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset()
        let mark = c.link.mark()
        dictateAndRelease(c, "longer-mix", hold: 1.0)
        // The pill shows "processing" now; it has no click target in that
        // state (only the resting pill starts a dictation by click).
        guard let pill = try c.pill().rect("pill") else { o.failures.append("no pill"); return o }
        let busy = c.link.state()["isTranscribing"] as? Bool == true
        try? c.safeClick(at: CGPoint(x: pill.midX, y: pill.midY), press: 0.08, what: "processing pill")
        Thread.sleep(forTimeInterval: 0.8)
        let started = c.link.events(since: mark).filter { $0.name == "recording_started" }.count
        _ = c.link.waitFor("pasted", since: mark, timeout: 40)
        Thread.sleep(forTimeInterval: 1.0)
        o.expect(busy, "the dictation had finished before the click")
        o.expect(started == 1, "a click on the processing pill started a recording")
        expectSequence(&o, Target.text, c, ["longer-mix"])
        // Then a click on the resting pill starts one at once.
        let mark2 = c.link.mark()
        try c.clickRestingPill()
        o.expect(c.link.waitFor("recording_started", since: mark2, timeout: 3) != nil, "the resting pill did not start")
        Input.shared.tap(.escape)
        _ = c.link.waitFor("cancelled", since: mark2, timeout: 3)
        return o
    }

    static func fnRepress(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset(substitute: "short-samantha")
        let mark = c.link.mark()
        Input.shared.fnDown()
        Thread.sleep(forTimeInterval: 1.2)
        Input.shared.fnUp()
        Input.shared.fnDown()          // no delay at all
        Thread.sleep(forTimeInterval: 1.2)
        Input.shared.fnUp()
        _ = c.link.waitFor("pasted", since: mark, timeout: 20)
        Thread.sleep(forTimeInterval: 2.5)
        let pastes = c.link.events(since: mark).filter { $0.name == "pasted" }.count
        o.expect(pastes == 2, "\(pastes) pastes for two holds")
        o.expect(c.link.state()["isRecording"] as? Bool == false, "still recording after both releases (microphone left open)")
        expectSequence(&o, Target.text, c, ["short-samantha", "short-samantha"])
        return o
    }

    static func tapThenHold(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset(substitute: "trip-karen")
        let mark = c.link.mark()
        Input.shared.fnDown()
        Thread.sleep(forTimeInterval: 0.05)
        Input.shared.fnUp()
        Input.shared.fnDown()          // no delay
        Thread.sleep(forTimeInterval: 1.5)
        Input.shared.fnUp()
        _ = c.link.waitFor("pasted", since: mark, timeout: 20)
        Thread.sleep(forTimeInterval: 2.0)
        let pastes = c.link.events(since: mark).filter { $0.name == "pasted" }.count
        o.expect(pastes == 1, "\(pastes) pastes for a tap and a hold")
        o.expect(c.link.state()["isRecording"] as? Bool == false, "still recording after the release (microphone left open)")
        expectSequence(&o, Target.text, c, ["trip-karen"])
        return o
    }

    static func rightOptionPaste(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset()
        let set = try c.link.command("setShortcut", ["keys": ["Right ⌥"]])
        o.expect((set["shortcut"] as? [String]) == ["Right ⌥"], "dictation key is \(set["shortcut"] ?? "nil")")
        defer { _ = try? c.link.command("setShortcut", ["keys": ["fn"]]) }
        let mark = c.link.mark()
        dictateAndRelease(c, "report-daniel", hold: 1.2, key: .rightOption)
        c.link.substitute(c.fixtures["trip-karen"].url)
        Input.shared.modifier(.rightOption, down: true)
        let firstPasted = c.link.waitFor("pasted", since: mark, timeout: 10)
        Thread.sleep(forTimeInterval: 0.8)
        let stillRecording = c.link.state()["isRecording"] as? Bool == true
        Thread.sleep(forTimeInterval: 0.5)
        Input.shared.modifier(.rightOption, down: false)
        _ = c.link.waitFor("pasted", since: mark, timeout: 20) { $0.string("text").contains("mountains") }
        Thread.sleep(forTimeInterval: 1.0)
        o.expect(firstPasted != nil, "dictation 1 was not pasted while the key was held")
        o.expect(stillRecording, "dictation 1's paste ended dictation 2's hold")
        expectSequence(&o, Target.text, c, ["report-daniel", "trip-karen"])
        return o
    }

    // MARK: Paste target and clipboard

    static var otherApp: URL {
        Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("JotAcceptanceOther.app")
    }

    static func otherText(_ c: Context) -> String {
        (try? String(contentsOf: c.link.directory.appendingPathComponent("other.txt"), encoding: .utf8)) ?? ""
    }

    static var frontmostBundle: String {
        Target.onMain { NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "" }
    }

    /// Opens (or brings forward) the second app; true once it is in front.
    @discardableResult
    static func activateOther(_ c: Context) -> Bool {
        let running = Target.onMain {
            NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == c.otherBundleID }
        }
        if running {
            Session.run("/usr/bin/open", ["-a", otherApp.path])
        } else {
            Session.run("/usr/bin/open", ["-a", otherApp.path, "--args", "--other-window",
                                          c.link.directory.appendingPathComponent("other.txt").path])
        }
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if frontmostBundle == c.otherBundleID { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return false
    }

    static func targetChanged(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset()
        activateOther(c)
        guard Target.focus() else { o.failures.append("could not bring the target back"); return o }
        Target.clear()
        let otherBefore = otherText(c)
        let rowsBefore = c.history().count
        let mark = c.link.mark()
        dictateAndRelease(c, "longer-mix", hold: 1.0)
        // Before the result is delivered, the other app comes to the front.
        o.expect(activateOther(c), "the second app did not come to the front")
        let busy = c.link.state()["isTranscribing"] as? Bool == true
        let copied = c.link.waitFor("clipboard_only", since: mark, timeout: 40)
        Thread.sleep(forTimeInterval: 1.5)
        o.expect(busy, "the result was delivered before the other app came forward (test did not overlap)")
        o.expect(copied != nil, "the result was not delivered to the clipboard only")
        o.expect(!c.link.events(since: mark).contains { $0.name == "pasted" }, "a paste was sent")
        o.expect(otherText(c) == otherBefore, "text was typed into the other app: \"\(otherText(c).prefix(40))\"")
        o.expect(Target.text.isEmpty, "text was typed into the first app after all")
        let board = clipboard
        let errors = Words.errors(reference: Words.normalize(c.fixtures["longer-mix"].expected), hypothesis: Words.normalize(board))
        o.expect(Double(errors) / Double(Words.normalize(c.fixtures["longer-mix"].expected).count) < 0.08,
                 "the clipboard does not hold the text: \"\(board.prefix(40))\"")
        o.expect(c.link.events(since: mark).contains { $0.name == "notice_shown" && $0.string("title") == "Copied. Press ⌘V to paste." },
                 "no \"Copied. Press ⌘V to paste.\" notice")
        o.expect(c.history().count == rowsBefore + 1, "no history row")
        o.expect(c.link.events(since: mark).first { $0.name == "history_written" }?.string("app") == c.runnerBundleID,
                 "the row is not for the app the dictation was for")
        Target.focus()
        return o
    }

    static func clickIntoField(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset(substitute: "trip-karen")
        try c.link.command("setStyle", ["kind": "other", "style": "veryCasual"])
        defer { _ = try? c.link.command("setStyle", ["kind": "other", "style": "formal"]) }
        o.expect(activateOther(c), "the second app did not come to the front")
        let otherBefore = otherText(c)
        let mark = c.link.mark()
        Input.shared.fnDown()
        Thread.sleep(forTimeInterval: 0.5)
        // The user clicks into the field of app 1 while still holding the key.
        Session.run("/usr/bin/open", ["-a", Bundle.main.bundleURL.path])
        Thread.sleep(forTimeInterval: 0.6)
        let frontAtRelease = frontmostBundle
        Thread.sleep(forTimeInterval: 0.6)
        Input.shared.fnUp()
        _ = c.link.waitFor("pasted", since: mark, timeout: 20)
        Thread.sleep(forTimeInterval: 1.0)
        let events = c.link.events(since: mark)
        o.expect(frontAtRelease == c.runnerBundleID, "app 1 was not in front at the release (\(frontAtRelease))")
        o.expect(events.first { $0.name == "recording_started" }?.string("target") == c.otherBundleID,
                 "the recording did not start with app 2 in front")
        o.expect(events.first { $0.name == "recording_stopped" }?.string("target") == c.runnerBundleID,
                 "the dictation was not for app 1")
        o.expect(Words.same(Target.text, c.fixtures["trip-karen"].expected), "app 1 got \"\(Target.text)\"")
        o.expect(Target.text.hasPrefix("we "), "not styled (very casual) for app 1: \"\(Target.text)\"")
        o.expect(otherText(c) == otherBefore, "text reached app 2")
        o.expect(events.first { $0.name == "history_written" }?.string("app") == c.runnerBundleID, "the row is not app 1's")
        return o
    }

    static func clipboardUserCopy(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset()
        let first = "acceptance first \(UUID().uuidString)"
        let second = "acceptance second \(UUID().uuidString)"
        setClipboard(first)
        let mark = c.link.mark()
        dictateAndRelease(c, "report-daniel", hold: 1.0)
        dictateAndRelease(c, "trip-karen", hold: 1.0)
        guard c.link.waitFor("pasted", since: mark, timeout: 20) != nil else { o.failures.append("nothing pasted"); return o }
        // The user copies something between the two pastes.
        Thread.sleep(forTimeInterval: 0.4)
        setClipboard(second)
        _ = c.link.waitFor("pasted", since: mark, timeout: 20) { $0.string("text").contains("mountains") }
        Thread.sleep(forTimeInterval: 2.5)
        let pastes = c.link.events(since: mark).filter { $0.name == "pasted" }.count
        o.expect(pastes == 2, "\(pastes) pastes")
        expectSequence(&o, Target.text, c, ["report-daniel", "trip-karen"])
        o.expect(clipboard == second, "the clipboard holds \"\(clipboard.prefix(50))\", not the user's later copy")
        return o
    }

    static func undoCardVsError(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset()
        let mark = c.link.mark()
        // Long enough that the corrupt one behind it fails after the cancel.
        dictateAndRelease(c, "longest-mix", hold: 1.0)
        dictateAndRelease(c, "corrupt", hold: 0.6)
        c.link.substitute(c.fixtures["trip-karen"].url)
        latchGesture(c, gap: 0.35)
        Thread.sleep(forTimeInterval: 0.5)
        let mark2 = c.link.mark()
        Input.shared.tap(.escape)
        guard c.link.waitFor("undo_offered", since: mark2, timeout: 3) != nil else {
            o.failures.append("no Undo offered"); return o
        }
        // The corrupt dictation fails while the card is up.
        let failed = c.link.waitFor("error_shown", since: mark2, timeout: 4.5)
        o.expect(failed != nil, "the failing dictation did not fail while the card was up")
        Thread.sleep(forTimeInterval: 0.3)
        let s = c.link.state()
        o.expect((s["notice"] as? String) == "Dictation cancelled", "the Undo card was replaced by \"\(s["notice"] ?? "")\"")
        try c.clickNotice("noticeAction", press: 0.08)
        o.expect(c.link.waitFor("undo_taken", since: mark2, timeout: 2) != nil, "Undo did not work")
        _ = c.link.waitFor("pasted", since: mark, timeout: 40) { $0.string("text").contains("mountains") }
        let errorCard = c.link.waitFor("notice_shown", since: mark2, timeout: 6) { $0.string("action").isEmpty }
        o.expect(errorCard != nil, "the error notice was never shown")
        if let errorCard, let taken = c.link.events(since: mark2).first(where: { $0.name == "undo_taken" }) {
            o.expect(errorCard.time > taken.time, "the error notice came before the Undo was taken")
        }
        expectSequence(&o, Target.text, c, ["longest-mix", "trip-karen"])
        _ = c.link.waitFor("notice_gone", since: mark2, timeout: 8)
        return o
    }

    static func historyTiming(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset()
        try c.link.command("deleteAllHistory")
        let seeded = try c.link.command("seedHistory", ["count": 5000], timeout: 120)
        o.note("seeded \(seeded["rows"] ?? "?") rows")
        let mark = c.link.mark()
        for _ in 0..<5 {
            try c.reset()
            _ = c.dictate("short-samantha", hold: 1.0)
            Thread.sleep(forTimeInterval: 0.5)
        }
        let samples = c.link.events(since: mark).filter { $0.name == "history_ms" }
        var perOp: [String: [Double]] = [:]
        for e in samples { perOp[e.string("op"), default: []].append(e.double("ms") ?? 0) }
        var total: [Double] = []
        let writes = perOp["write"] ?? [], pastes = perOp["paste-time"] ?? []
        for i in 0..<min(writes.count, pastes.count) { total.append(writes[i] + pastes[i]) }
        func median(_ v: [Double]) -> Double { let s = v.sorted(); return s.isEmpty ? -1 : s[s.count / 2] }
        o.note(String(format: "history code per dictation with 5,000 rows: median %.0f ms (write %.0f ms, paste time %.0f ms), worst %.0f ms",
                      median(total), median(writes), median(pastes), total.max() ?? -1))
        o.expect(total.count == 5, "measured \(total.count) of 5 dictations")
        try c.link.command("deleteAllHistory")
        return o
    }

    // MARK: Polish

    /// The user's own models, set aside with the rest of the app's data for
    /// the run. Polish scenarios that need a model note that they could not
    /// run when there is none (nothing is downloaded during a test).
    static var setAsideModels: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Jott.acceptance-saved/AppSupport/Models", isDirectory: true)
    }

    static func polishRow(_ c: Context, since mark: UInt64) -> [String: Any]? {
        _ = c.link.waitFor("polish", since: mark, timeout: 10)
        return c.history().first
    }

    static func polishOn(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset()
        let set = try c.link.command("setPolish", ["mode": "on", "models": setAsideModels.path])
        guard set["active"] as? Bool == true else {
            o.note("no Polish model in \(setAsideModels.path): download it in Settings first; not run")
            try c.link.command("setPolish", ["mode": "off"])
            return o
        }
        // Warm: one dictation loads the model and its instructions.
        _ = c.dictate("fillers-daniel", hold: 2.0, timeout: 60)
        try c.reset()
        let r = c.dictate("fillers-daniel", hold: 2.0)
        let f = c.fixtures["fillers-daniel"]
        o.expect(!r.text.isEmpty, "nothing pasted")
        o.expect(Words.same(r.text, f.expected, optional: f.optional), "words changed: \"\(r.text)\" vs \"\(f.expected)\"")
        let row = polishRow(c, since: r.mark)
        let timings = row?["timings"] as? String ?? ""
        o.expect(timings.contains("polish "), "history timings have no Polish note: \(timings)")
        o.expect((row?["raw"] as? String ?? "") != "", "history lost the original text")
        o.note("pasted \"\(r.text)\"; \(timings.components(separatedBy: " · ").first { $0.hasPrefix("polish") } ?? "")")
        if let latency = r.latency { o.note(String(format: "release to paste %.0f ms", latency * 1000)) }
        try c.link.command("setPolish", ["mode": "off"])
        return o
    }

    static func polishNoModel(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset()
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("jot-acceptance-no-models", isDirectory: true)
        let set = try c.link.command("setPolish", ["mode": "on", "models": empty.path])
        o.expect(set["active"] as? Bool == false, "Polish claims a model where there is none")
        let r = c.dictate("fillers-daniel", hold: 2.0)
        let f = c.fixtures["fillers-daniel"]
        o.expect(Words.same(r.text, f.expected, optional: f.optional), "pasted \"\(r.text)\"")
        let events = c.link.events(since: r.mark).map(\.name)
        o.expect(!events.contains("polish"), "Polish ran without a model")
        let timings = c.history().first?["timings"] as? String ?? ""
        o.expect(!timings.contains("polish"), "history mentions Polish: \(timings)")
        try c.link.command("setPolish", ["mode": "off"])
        return o
    }

    static func polishLate(_ c: Context) throws -> Outcome {
        var o = Outcome()
        try c.reset()
        // A deadline of 10 ms after the recording is handed over cannot be met.
        let set = try c.link.command("setPolish", ["mode": "on", "models": setAsideModels.path, "deadline": 0.01])
        guard set["active"] as? Bool == true else {
            o.note("no Polish model in \(setAsideModels.path): not run")
            try c.link.command("setPolish", ["mode": "off"])
            return o
        }
        let r = c.dictate("fillers-daniel", hold: 2.0)
        let f = c.fixtures["fillers-daniel"]
        o.expect(Words.same(r.text, f.expected, optional: f.optional), "pasted \"\(r.text)\"")
        let timings = polishRow(c, since: r.mark)?["timings"] as? String ?? ""
        o.expect(timings.contains("polish skipped"), "the late reply was not recorded as skipped: \(timings)")
        try c.link.command("setPolish", ["mode": "off"])
        return o
    }

    static func timing(_ c: Context) throws -> Outcome {
        var o = Outcome()
        var samples: [Double] = []
        for _ in 0..<10 {
            try c.reset()
            let r = c.dictate("short-samantha", hold: 1.2)
            if let latency = r.latency { samples.append(latency) }
            o.expect(Words.same(r.text, c.fixtures["short-samantha"].expected), "pasted \"\(r.text)\"")
        }
        c.releaseToPaste = samples
        let sorted = samples.sorted()
        if !sorted.isEmpty {
            let median = sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
            o.note(String(format: "release to paste over %d runs: median %.0f ms, worst %.0f ms, best %.0f ms",
                          sorted.count, median * 1000, sorted.last! * 1000, sorted.first! * 1000))
        }
        o.expect(samples.count == 10, "only \(samples.count) of 10 runs pasted")
        return o
    }
}
