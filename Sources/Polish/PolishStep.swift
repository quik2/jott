import Foundation

/// The decisions around one Polish request that need no model: how long it
/// may take, what happens to the model's reply, and what the history row
/// says. Pure; the test runner compiles this file.
enum PolishStep {
    /// What happened to one dictation's text.
    enum Outcome: Equatable {
        /// The reply passed the guard and was typed.
        case polished
        /// The model replied but the guard refused it; the rule-cleaned text was typed.
        case fellBack(PolishGuard.Rejection)
        /// The model did not run, or did not finish in time; the rule-cleaned text was typed.
        case skipped(Skip)
        /// A long dictation of which only the first `polished` of `of`
        /// pieces were done in time: their replies were typed, and the rest
        /// as the rules left it.
        case partly(polished: Int, of: Int)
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
    }

    // MARK: - Deadline

    /// How long Polish may take, counted from when it starts (not from the
    /// key being let go: Whisper's time on a long recording must not eat
    /// it): `base` plus `perWord` for every word, at most `cap`. Measured on
    /// an M2 Max (docs/DESIGN.md, "The deadline"): with the model warm,
    /// Polish takes about 0.35 s for 50 words and 1.1 s for 180, so this is
    /// generous; it only bites when the model is cold or the GPU busy, and
    /// no dictation waits more than five seconds for Polish.
    /// Max (Gemma 4 12B) is about three times slower: with the context in
    /// the prompt it took a median of 1.2 s for up to 20 words and 1.7 s for
    /// 21 to 80 (docs/DESIGN.md, "The deadline"), so it gets 2 s plus 25 ms a
    /// word (still at most `cap`) instead of having short dictations fall back.
    static let deadlineBase: TimeInterval = 1.0
    static let deadlinePerWord: TimeInterval = 0.012
    static let deadlineBaseLarge: TimeInterval = 2.0
    static let deadlinePerWordLarge: TimeInterval = 0.025
    static let deadlineCap: TimeInterval = 5.0

    static func deadline(words: Int, large: Bool = false) -> TimeInterval {
        let (base, perWord) = large ? (deadlineBaseLarge, deadlinePerWordLarge) : (deadlineBase, deadlinePerWord)
        return min(deadlineCap, base + perWord * Double(max(0, words)))
    }

    // MARK: - The reply

    // MARK: - The input

    /// What the model is given: Whisper's own text with the spoken emoji
    /// applied, not the rules' text. The rules' punctuation anchored the
    /// model ("Alright bro," kept its comma, "6:15, no wait, 6:30" its
    /// correction), and measured on 200 held-out dictations the model did
    /// better from Whisper's text with both models (docs/DESIGN.md,
    /// "Measured"). The rules' text is still what a refusal types.
    static func modelInput(whisper: String) -> String {
        SpokenEmoji.apply(whisper.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The model's input with the replacements applied: Whisper's text
    /// (`modelInput`), unless a replacement found in the rules' text is not
    /// found in it (a filler between a phrase's words), and then the rules'
    /// text, so no replacement is lost.
    static func replacedInput(whisper: String, ruled: ReplacementRules.Output,
                              replacements: [DictionaryReplacement]) -> ReplacementRules.Output {
        let raw = ReplacementRules.apply(replacements, to: modelInput(whisper: whisper))
        return raw.protected.count == ruled.protected.count ? raw : ruled
    }

    struct Result: Equatable {
        let text: String
        let outcome: Outcome
        /// Where each protected text sits in `text` (character offsets), for Style.
        let protected: [Range<Int>]
    }

    /// Turns the model's reply into the text to type. `input` is what the
    /// model was given (the rule-cleaned text with replacements applied);
    /// `protectedTexts` are the replacements' `written` texts in `input`, in order.
    /// The reply is typed as the model wrote it (less markup and dashes,
    /// `withoutMarkup`, `plainPunctuation`) unless the guard finds it
    /// broken; then the input is typed, never a part of the reply.
    /// `dictionary`: the Dictionary's words. `chat`: personal or work
    /// messages, where a semicolon reads stiff. `fallback`: what a refusal
    /// types when it is not `input` (the rules' text, when the model was
    /// given Whisper's). `pieces`: only some pieces of a long dictation were
    /// polished (the reply holds the rest as given).
    static func finish(
        input: String,
        reply: String,
        protectedTexts: [String],
        inputProtected: [Range<Int>],
        keepsCode: Bool = false,
        dictionary: [String] = [],
        chat: Bool = false,
        fallback: ReplacementRules.Output? = nil,
        pieces: (polished: Int, of: Int)? = nil
    ) -> Result {
        let cleaned = withDictatedEmoji(
            plainPunctuation(withoutMarkup(PolishPrompt.cleanedReply(reply), input: input, keepsCode: keepsCode),
                             input: input, dictionary: dictionary, chat: chat),
            input: input)
        if let why = PolishGuard.check(input: input, output: cleaned, protectedTexts: protectedTexts) {
            return Result(text: fallback?.text ?? input, outcome: .fellBack(why), protected: fallback?.protected ?? inputProtected)
        }
        let outcome = pieces.map { Outcome.partly(polished: $0.polished, of: $0.of) } ?? .polished
        return Result(text: cleaned, outcome: outcome, protected: ranges(of: protectedTexts, in: cleaned))
    }

    /// Jott types plain text: the model's Markdown and HTML (`code`, **bold**,
    /// # headings, <li>) are removed unless the dictation itself had them.
    /// Lists stay as "1. " or "- " lines. `keepsCode`: the place shows
    /// Markdown (an AI assistant, a code editor), so `code` stays.
    static func withoutMarkup(_ reply: String, input: String, keepsCode: Bool = false) -> String {
        var text = reply
        if !input.contains("<") {
            text = text.replacingOccurrences(of: "</?[A-Za-z][A-Za-z0-9]*[^<>]*>", with: "", options: .regularExpression)
        }
        for mark in ["`", "**", "__", "~~"] where !input.contains(mark) && !(keepsCode && mark == "`") {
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

    /// An emoji the speaker said ("sounds good fire emoji") is as deliberate
    /// as a word, but a model told someone "hardly ever uses emoji" may leave
    /// it out. The emoji that end the dictation, when the reply has none of
    /// them, go back at the reply's end (in place of a final full stop).
    static func withDictatedEmoji(_ reply: String, input: String) -> String {
        var tail = input.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = tail.last, ".!?".contains(last) || last.isWhitespace { tail.removeLast() }
        var emoji: [Character] = []
        while let last = tail.last, last.isEmojiLike {
            emoji.insert(last, at: 0)
            tail.removeLast()
            while tail.last?.isWhitespace == true { tail.removeLast() }
        }
        guard !emoji.isEmpty, !emoji.contains(where: { reply.contains($0) }) else { return reply }
        var text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return reply }
        if text.hasSuffix("."), !text.hasSuffix("..") { text.removeLast() }
        return text + " " + String(emoji)
    }

    /// Personal and work messages: casual places, where a semicolon reads stiff.
    static func isChat(_ kind: AppKind) -> Bool { kind == .personal || kind == .work }

    /// Hardly anyone types an em dash, and models love one: an em or en dash
    /// the dictation did not have (nor a Dictionary entry) becomes the plain
    /// punctuation the sentence needs, the words untouched. Between digits a
    /// hyphen ("6-8"); at a line's start a list dash ("- "); at the end,
    /// nothing; before a capital (a new sentence), a full stop; otherwise a
    /// comma ("the dashboard, which is down, needs"). In a chat a semicolon
    /// the dictation did not have becomes a full stop, the next word
    /// capitalised (Style and the texting style decide case afterwards).
    static func plainPunctuation(_ reply: String, input: String, dictionary: [String] = [], chat: Bool = false) -> String {
        var text = reply
        let dashes = "\u{2014}\u{2013}"
        let dictated = input.contains(where: { dashes.contains($0) })
            || dictionary.contains { $0.contains(where: { dashes.contains($0) }) }
        if !dictated, text.contains(where: { dashes.contains($0) }) {
            text = text.replacingOccurrences(of: "(?m)^([ \\t]*)[\u{2014}\u{2013}][ \\t]*", with: "$1- ", options: .regularExpression)
                .replacingOccurrences(of: "(?<=\\d)[ \\t]*[\u{2014}\u{2013}][ \\t]*(?=\\d)", with: "-", options: .regularExpression)
                .replacingOccurrences(of: "[ \\t]*[\u{2014}\u{2013}][ \\t]*(?=\\n|$)", with: "", options: .regularExpression)
            text = joinedAtMarks(text, pattern: "[ \\t]*[\u{2014}\u{2013}]+[ \\t]*", fullStopBeforeCapital: true)
        }
        if chat, !input.contains(";"), text.contains(";") {
            text = joinedAtMarks(text.replacingOccurrences(of: "[ \\t]*;[ \\t]*(?=\\n|$)", with: "", options: .regularExpression),
                                 pattern: "[ \\t]*;[ \\t]*", fullStopEverywhere: true)
        }
        return text
    }

    /// Each match of `pattern` (a mark between words) as ", " or ". ": a full
    /// stop where a new sentence starts (or every time), nothing more where
    /// the text before already ends in punctuation.
    private static func joinedAtMarks(_ text: String, pattern: String, fullStopBeforeCapital: Bool = false,
                                      fullStopEverywhere: Bool = false) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        var output = "", last = 0
        var capitalizeAt: Int?
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            output += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            last = match.range.location + match.range.length
            let after = ns.substring(from: last)
            let next = after.first
            let nextWord = after.prefix { !$0.isWhitespace }
            let newSentence = fullStopEverywhere || (fullStopBeforeCapital && next?.isUppercase == true
                && !["I", "I'm", "I'll", "I'd", "I've"].contains(String(nextWord.filter { $0.isLetter || $0 == "'" })))
            if let end = output.last, ".,;:!?".contains(end) {
                output += " "
            } else {
                output += newSentence ? ". " : ", "
                if newSentence { capitalizeAt = (output as NSString).length }
            }
            if let at = capitalizeAt, at == (output as NSString).length, let first = next, first.isLowercase {
                output += first.uppercased()
                last += (String(first) as NSString).length
            }
            capitalizeAt = nil
        }
        return output + ns.substring(from: last)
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
    /// "polish fell back (answered) 380 ms", "polish skipped (late) 2000 ms",
    /// "polish 2 of 3 pieces (late) 4800 ms".
    static func summary(_ outcome: Outcome, milliseconds: Double) -> String {
        let time = DictationTimings.format(milliseconds)
        switch outcome {
        case .polished: return "polish \(time)"
        case .fellBack(let why): return "polish fell back (\(why.rawValue)) \(time)"
        case .skipped(let why): return "polish skipped (\(why.rawValue)) \(time)"
        case .partly(let polished, let of): return "polish \(polished) of \(of) pieces (\(Skip.late.rawValue)) \(time)"
        }
    }
}
