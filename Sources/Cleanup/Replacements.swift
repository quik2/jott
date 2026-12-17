import Foundation

/// "When Jott hears X, write Y" (the Dictionary's Replacements). Pure and
/// deterministic; the test runner compiles this file.
///
/// Applied to the cleaned text after `RuleCleanup.clean` and before
/// `StyleRules.apply`. Each inserted `written` is reported as a protected
/// range so the style step leaves it exactly as typed.
enum ReplacementRules {
    static let maxHeardLength = 60
    static let maxWrittenLength = 2000

    struct Output: Equatable {
        var text: String
        /// Character offsets in `text` of every inserted `written`.
        var protected: [Range<Int>]
    }

    /// Runs of letters and digits, lowercased. Everything else (spaces, line
    /// breaks, punctuation, apostrophes) separates words, which is what lets
    /// "Blue Harbor's" match "blue harbor" and keep its "'s".
    static func words(_ text: String) -> [String] {
        let chars = Array(text)
        return tokenRanges(chars).map { String(chars[$0]).lowercased() }
    }

    /// Replaces every whole-word (or whole-phrase) occurrence of a `heard`,
    /// ignoring case. Between the words of a phrase the text may have any
    /// run of spaces, line breaks and punctuation (Whisper's "Whisper, Flow"
    /// or "Whisper\n Flow"); symbols or other words in between never match.
    /// At each position the longest `heard` wins. One pass from left to
    /// right over the original text, so an inserted `written` is never
    /// scanned again. Punctuation after a match stays where it was.
    static func apply(_ replacements: [DictionaryReplacement], to text: String) -> Output {
        let rules = replacements
            .map { r in (words: r.matchCase == true ? exactWords(r.heard) : words(r.heard),
                         matchCase: r.matchCase == true, written: Array(r.written)) }
            .filter { !$0.words.isEmpty && !$0.written.isEmpty }
            .sorted {
                if $0.words.count != $1.words.count { return $0.words.count > $1.words.count }
                return $0.words.joined().count > $1.words.joined().count
            }
        let chars = Array(text)
        guard !rules.isEmpty, !chars.isEmpty else { return Output(text: text, protected: []) }

        let tokens = tokenRanges(chars)
        let tokenExact = tokens.map { String(chars[$0]) }
        let tokenWords = tokenExact.map { $0.lowercased() }
        var out: [Character] = []
        out.reserveCapacity(chars.count)
        var protected: [Range<Int>] = []
        var copiedUpTo = 0
        var t = 0
        while t < tokens.count {
            var match: (written: [Character], lastToken: Int)?
            for rule in rules where t + rule.words.count <= tokens.count {
                var matches = true
                for k in 0..<rule.words.count {
                    if (rule.matchCase ? tokenExact[t + k] : tokenWords[t + k]) != rule.words[k] { matches = false; break }
                    if k > 0, !chars[tokens[t + k - 1].upperBound..<tokens[t + k].lowerBound].allSatisfy(isPhraseGap) {
                        matches = false
                        break
                    }
                }
                if matches {
                    match = (rule.written, t + rule.words.count - 1)
                    break
                }
            }
            guard let match else {
                t += 1
                continue
            }
            out.append(contentsOf: chars[copiedUpTo..<tokens[t].lowerBound])
            let start = out.count
            out.append(contentsOf: match.written)
            protected.append(start..<out.count)
            copiedUpTo = tokens[match.lastToken].upperBound
            t = match.lastToken + 1
        }
        guard !protected.isEmpty else { return Output(text: text, protected: []) }
        out.append(contentsOf: chars[copiedUpTo...])
        return Output(text: String(out), protected: protected)
    }

    /// Validates and appends one replacement. `heard` is trimmed and its
    /// spaces collapsed; `written` is trimmed at its ends only (its inside,
    /// capitals and line breaks included, is kept as typed).
    static func adding(
        heard: String,
        written: String,
        matchCase: Bool = false,
        to list: [DictionaryReplacement]
    ) -> (list: [DictionaryReplacement], result: ReplacementAddResult) {
        let heard = heard.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let written = written.trimmingCharacters(in: .whitespacesAndNewlines)
        let heardWords = words(heard)
        guard !heardWords.isEmpty, !written.isEmpty else { return (list, .empty) }
        guard heard.count <= maxHeardLength else { return (list, .heardTooLong) }
        guard written.count <= maxWrittenLength else { return (list, .writtenTooLong) }
        if let existing = list.first(where: { words($0.heard) == heardWords }) {
            return (list, .duplicate(existing.heard))
        }
        let replacement = DictionaryReplacement(heard: heard, written: written, matchCase: matchCase ? true : nil)
        return (list + [replacement], .added(replacement))
    }

    /// `words`, keeping their capitals (a case-matching replacement).
    static func exactWords(_ text: String) -> [String] {
        let chars = Array(text)
        return tokenRanges(chars).map { String(chars[$0]) }
    }

    /// The vocabulary string given to Whisper: the Dictionary's words only.
    /// A replacement's written text is deliberately NOT given to Whisper as a
    /// hint. A replacement means "when Jott hears X, write Y"; hinting Y
    /// changes what Jott hears, so Whisper writes something close to Y that no
    /// longer matches X, and the replacement never fires (it wrote
    /// "BlueHarbor's" for a rule "blue harbor" -> "BlueHarbor-9"). Names Jott
    /// should hear go in the Dictionary.
    static func promptVocabulary(dictionary: String, replacements: [DictionaryReplacement]) -> String {
        dictionary
    }

    // MARK: - Private

    private static func isWordCharacter(_ c: Character) -> Bool { c.isLetter || c.isNumber }

    /// What Whisper puts between the words of a phrase: whitespace, line
    /// breaks, and sentence punctuation, dashes, apostrophes and quotes. Not
    /// "&", "/", "@" and the like, which join different things.
    private static let phraseGapPunctuation: Set<Character> = [
        ",", ".", ";", ":", "!", "?", "\u{2026}", "-", "\u{2013}", "\u{2014}",
        "'", "\u{2019}", "\"", "\u{201C}", "\u{201D}",
    ]

    private static func isPhraseGap(_ c: Character) -> Bool {
        c.isWhitespace || c.isNewline || phraseGapPunctuation.contains(c)
    }

    private static func tokenRanges(_ chars: [Character]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start: Int?
        for (i, c) in chars.enumerated() {
            if isWordCharacter(c) {
                if start == nil { start = i }
            } else if let s = start {
                ranges.append(s..<i)
                start = nil
            }
        }
        if let s = start { ranges.append(s..<chars.count) }
        return ranges
    }
}

/// UserDefaults storage for the replacements: one JSON array under a key of
/// its own, oldest first.
enum ReplacementStore {
    static let key = "dictionary_replacements"

    static func load(from defaults: UserDefaults) -> [DictionaryReplacement] {
        guard let data = defaults.data(forKey: key),
              let list = try? JSONDecoder().decode([DictionaryReplacement].self, from: data) else { return [] }
        return list
    }

    static func save(_ list: [DictionaryReplacement], to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        defaults.set(data, forKey: key)
    }
}
