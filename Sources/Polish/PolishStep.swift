import Foundation

/// The decisions around one Polish request that need no model: how long it
/// may take, what happens to the model's reply, and what the history row
/// says. Pure; the test runner compiles this file.
enum PolishStep {
    /// What happened to one dictation's text.
    enum Outcome: Equatable {
        /// The reply passed the projection and the guard and was typed.
        case polished
        /// The model replied but the guard refused it; the rule-cleaned text was typed.
        case fellBack(PolishGuard.Rejection)
        /// The model did not run, or did not finish in time; the rule-cleaned text was typed.
        case skipped(Skip)
    }

    enum Skip: String, Equatable {
        /// Still loading or preparing its instructions when the time ran out.
        case notReady = "not ready"
        /// Started but did not finish before the deadline.
        case late
        /// The engine failed (the model could not be loaded or decoding failed).
        case failed
        /// Nothing to polish (a voice macro, or empty text).
        case nothing
        /// The profile for this app asks for the rules only (`EditLevel.none`).
        case rulesOnly = "rules only"
    }

    // MARK: - Deadline

    /// How long Polish may take, counted from when it starts (not from the
    /// key being let go: Whisper's time on a long recording must not eat
    /// it): `base` plus `perWord` for every word, at most `cap`. Measured on
    /// an M2 Max (docs/DESIGN.md, "The deadline"): with the model warm,
    /// Polish takes about 0.35 s for 50 words and 1.1 s for 180, so this is
    /// generous; it only bites when the model is cold or the GPU busy, and
    /// no dictation waits more than five seconds for Polish.
    /// Max (Gemma 4 12B) writes about 2.6 times slower: 1.6 s for 50 words
    /// and 4.2 s for 180 on the same Mac, so it gets 25 ms a word (still at
    /// most `cap`) instead of having most dictations fall back.
    static let deadlineBase: TimeInterval = 1.0
    static let deadlinePerWord: TimeInterval = 0.012
    static let deadlinePerWordLarge: TimeInterval = 0.025
    static let deadlineCap: TimeInterval = 5.0

    static func deadline(words: Int, perWord: TimeInterval = deadlinePerWord) -> TimeInterval {
        min(deadlineCap, deadlineBase + perWord * Double(max(0, words)))
    }

    // MARK: - The reply

    struct Result: Equatable {
        let text: String
        let outcome: Outcome
        /// Where each protected text sits in `text` (character offsets), for Style.
        let protected: [Range<Int>]
    }

    /// Turns the model's reply into the text to type. `input` is what the
    /// model was given (the rule-cleaned text with replacements applied);
    /// `protectedTexts` are the replacements' `written` texts in `input`, in order.
    static func finish(
        input: String,
        reply: String,
        glossary: [String],
        protectedTexts: [String],
        inputProtected: [Range<Int>],
        level: PolishProjection.Level = .full,
        allowedEmoji: Set<String> = []
    ) -> Result {
        let fallback = { (why: PolishGuard.Rejection) in
            Result(text: input, outcome: .fellBack(why), protected: inputProtected)
        }
        let cleaned = withoutMarkup(PolishPrompt.cleanedReply(reply), input: input)
        if PolishText.words(cleaned).isEmpty { return fallback(.empty) }
        if PolishGuard.answered(input: input, modelOutput: cleaned) { return fallback(.answered) }
        let projected = PolishProjection.project(input: input, output: cleaned, glossary: glossary, level: level)
        if let why = PolishGuard.check(input: input, output: projected, glossary: glossary,
                                       protectedTexts: protectedTexts, allowedEmoji: allowedEmoji) {
            return fallback(why)
        }
        return Result(text: projected, outcome: .polished, protected: ranges(of: protectedTexts, in: projected))
    }

    /// Jot types plain text: the model's Markdown and HTML (`code`, **bold**,
    /// # headings, <li>) are removed unless the dictation itself had them.
    /// Lists stay as "1. " or "- " lines.
    static func withoutMarkup(_ reply: String, input: String) -> String {
        var text = reply
        if !input.contains("<") {
            text = text.replacingOccurrences(of: "</?[A-Za-z][A-Za-z0-9]*[^<>]*>", with: "", options: .regularExpression)
        }
        for mark in ["`", "**", "__", "~~"] where !input.contains(mark) {
            text = text.replacingOccurrences(of: mark, with: "")
        }
        if !input.contains("#") {
            text = text.replacingOccurrences(of: "(?m)^[ \\t]*#{1,6}[ \\t]+", with: "", options: .regularExpression)
        }
        if !input.contains("*") {
            // "* item" bullets become "- item"; any other asterisk goes.
            text = text.replacingOccurrences(of: "(?m)^([ \\t]*)\\*[ \\t]+", with: "$1- ", options: .regularExpression)
                .replacingOccurrences(of: "*", with: "")
        }
        return text
    }

    /// Character offsets of each text, found in order without overlapping.
    /// The guard has already checked that all of them are there.
    static func ranges(of texts: [String], in output: String) -> [Range<Int>] {
        let characters = Array(output)
        var ranges: [Range<Int>] = []
        var start = 0
        for text in texts {
            let needle = Array(text)
            guard !needle.isEmpty, needle.count <= characters.count else { continue }
            var found: Int?
            var position = start
            while position + needle.count <= characters.count {
                if Array(characters[position..<position + needle.count]) == needle { found = position; break }
                position += 1
            }
            guard let found else { continue }
            ranges.append(found..<found + needle.count)
            start = found + needle.count
        }
        return ranges
    }

    // MARK: - The history row

    /// The words for the timings line (never any text): "polish 412 ms",
    /// "polish fell back (negation added) 380 ms", "polish skipped (late) 2000 ms".
    static func summary(_ outcome: Outcome, milliseconds: Double) -> String {
        let time = DictationTimings.format(milliseconds)
        switch outcome {
        case .polished: return "polish \(time)"
        case .fellBack(let why): return "polish fell back (\(why.rawValue)) \(time)"
        case .skipped(let why): return "polish skipped (\(why.rawValue)) \(time)"
        }
    }
}
