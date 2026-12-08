import Foundation

/// Rule-based (Tier 0) cleanup of a Whisper transcript.
///
/// A Swift port of an earlier Python implementation (`tier0_clean`, not in
/// this repository), kept byte-identical to the Python for every input. Deterministic and conservative: no model, no
/// I/O. When a rule is unsure it leaves the text alone, because this tier must
/// never change what the speaker meant. Self-corrections ("Tuesday, no wait,
/// Wednesday") are deliberately NOT handled here; that is Tier 1's job.
///
/// Porting notes (Python `re` versus ICU / `NSRegularExpression`):
/// - Python's `\s`, `\w`, `\d` and `\b` are spelled out as explicit classes
///   (`ws`, `wordClass`, `\p{Nd}`, `notWordAfter`) because ICU's built-in
///   classes differ (ICU `\w` also matches combining marks and every
///   connector punctuation mark, for example). These classes were checked
///   against Python 3.14 for every code point.
/// - `re.IGNORECASE` is not used. Python's case-insensitive matching of an
///   ASCII letter also accepts U+0130 and U+0131 for "i", U+017F for "s" and
///   U+212A for "k"; ICU's case folding does not agree, so every literal word
///   is expanded into explicit per-letter classes (`ci`). The one backreference
///   (`(the|a|...)(?:,?\s+\1)+`) is expanded the same way (see `repeatRE`).
/// - Python indexes strings by code point, `NSString` by UTF-16 unit. All
///   index math here stays in UTF-16 on `NSString`, and every regex class
///   matches whole code points, so slices never split a surrogate pair.
/// - `str.strip()`, `str.lower()` and `str.isalnum()` are reimplemented on
///   Unicode scalars (`pyStrip`, `pyLowerASCII`, `pyIsAlnum`, ...), and
///   strings are compared scalar by scalar (Swift's `==` uses canonical
///   equivalence, Python's does not).
enum RuleCleanup {
    /// Returns the cleaned text, or "" where the Python returns EMPTY (nothing
    /// but filler was dictated). Python never returns "" itself, so "" is an
    /// unambiguous sentinel here. (In Python a dictation that cleans to the
    /// literal text "EMPTY" collides with the sentinel; here it is returned as
    /// "EMPTY".)
    static func clean(_ raw: String) -> String {
        var text = normalise(raw)
        if text.isEmpty {
            return ""
        }
        text = removeHesitations(text)
        text = removeInterjections(text)
        text = collapseRepeats(text)
        text = removeRestarts(text)
        text = tidyPunctuation(text)
        text = capitaliseSentences(text)
        if asciiAlnumRE.firstMatch(in: text, range: fullRange(text)) == nil {
            return ""
        }
        return text
    }

    // MARK: - Python string semantics

    /// Code points for which Python's `str.isspace()` is true (and so what
    /// `\s`, `str.split()` and `str.strip()` treat as whitespace).
    private static let whitespaceRanges: [ClosedRange<UInt32>] = [
        0x09...0x0D, 0x1C...0x20, 0x85...0x85, 0xA0...0xA0, 0x1680...0x1680,
        0x2000...0x200A, 0x2028...0x2029, 0x202F...0x202F, 0x205F...0x205F,
        0x3000...0x3000,
    ]

    /// Python `\s` as an ICU class body (without brackets).
    private static let wsBody: String = whitespaceRanges.map { range in
        range.lowerBound == range.upperBound
            ? hexEscape(range.lowerBound)
            : hexEscape(range.lowerBound) + "-" + hexEscape(range.upperBound)
    }.joined()

    /// Python `\s`.
    private static let ws = "[" + wsBody + "]"

    /// Python `\w` is `str.isalnum()` (letters and numbers) plus underscore,
    /// which is `[\p{L}\p{N}_]`, except that Apple's ICU gives some private-use
    /// code points (U+F882 and others) a letter category; Python does not.
    private static func wordClass(adding extra: String = "") -> String {
        "[[\\p{L}\\p{N}_" + extra + "]--[\\x{E000}-\\x{F8FF}\\x{F0000}-\\x{FFFFD}\\x{100000}-\\x{10FFFD}]]"
    }

    /// Python `\b` directly after a word character: the next code point is
    /// not a word character.
    private static let notWordAfter = "(?!" + wordClass() + ")"

    private static func hexEscape(_ value: UInt32) -> String {
        "\\x{" + String(value, radix: 16, uppercase: true) + "}"
    }

    private static func isPySpace(_ scalar: Unicode.Scalar) -> Bool {
        whitespaceRanges.contains { $0.contains(scalar.value) }
    }

    /// Python `str.isalnum()` for a single code point.
    private static func pyIsAlnum(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber:
            return true
        default:
            return false
        }
    }

    /// Python `s.strip(chars)` / `s.strip()`.
    private static func pyStrip(_ s: String, _ isStripped: (Unicode.Scalar) -> Bool = isPySpace) -> String {
        pyRStrip(pyLStrip(s, isStripped), isStripped)
    }

    private static func pyLStrip(_ s: String, _ isStripped: (Unicode.Scalar) -> Bool = isPySpace) -> String {
        let scalars = s.unicodeScalars
        guard let first = scalars.firstIndex(where: { !isStripped($0) }) else { return "" }
        return String(scalars[first...])
    }

    private static func pyRStrip(_ s: String, _ isStripped: (Unicode.Scalar) -> Bool = isPySpace) -> String {
        let scalars = s.unicodeScalars
        guard let last = scalars.lastIndex(where: { !isStripped($0) }) else { return "" }
        return String(scalars[...last])
    }

    /// Python `s.lower()` when the result is pure ASCII, else nil. Only used to
    /// compare against ASCII word lists, so a nil means "not in the list".
    /// The only non-ASCII code point whose lowercase is ASCII is U+212A
    /// (Kelvin sign, lowercases to "k").
    private static func pyLowerASCII(_ s: String) -> String? {
        var out = String.UnicodeScalarView()
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 0x41...0x5A:
                out.append(Unicode.Scalar(scalar.value + 0x20)!)
            case 0x00...0x7F:
                out.append(scalar)
            case 0x212A:
                out.append("k")
            default:
                return nil
            }
        }
        return String(out)
    }

    /// `len(s.lower())` in code points. Lowercasing preserves length except
    /// for U+0130, which lowercases to two code points ("i" + U+0307).
    private static func pyLowerLength(_ s: String) -> Int {
        s.unicodeScalars.reduce(0) { $0 + ($1.value == 0x130 ? 2 : 1) }
    }

    /// Python string equality (code point by code point).
    private static func same(_ a: String, _ b: String) -> Bool {
        a.unicodeScalars.elementsEqual(b.unicodeScalars)
    }

    // MARK: - Regex helpers

    private static func regex(_ pattern: String) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern)
        } catch {
            fatalError("RuleCleanup: invalid pattern \(pattern): \(error)")
        }
    }

    private static func fullRange(_ s: String) -> NSRange {
        NSRange(location: 0, length: (s as NSString).length)
    }

    /// Python `re.IGNORECASE` matching of a lowercase ASCII literal, spelled
    /// as explicit classes. Only call this on plain words, never on regex
    /// syntax (it would expand the letters of `\s` and friends).
    private static func ci(_ word: String) -> String {
        word.unicodeScalars.map { scalar -> String in
            switch scalar {
            case "i": return "[Ii\\x{130}\\x{131}]"
            case "k": return "[Kk\\x{212A}]"
            case "s": return "[Ss\\x{17F}]"
            case "a"..."z": return "[" + String(scalar).uppercased() + String(scalar) + "]"
            default: return String(scalar)
            }
        }.joined()
    }

    /// Words separated by `\s+`, case-insensitive.
    private static func ciWords(_ phrase: String) -> String {
        phrase.split(separator: " ").map { ci(String($0)) }.joined(separator: ws + "+")
    }

    /// `regex.sub(function, text)`: replace every non-overlapping match.
    private static func substituteAll(
        _ regex: NSRegularExpression,
        in text: String,
        _ replacement: (NSTextCheckingResult, NSString) -> String
    ) -> String {
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        if matches.isEmpty {
            return text
        }
        var out = ""
        var cursor = 0
        for match in matches {
            out += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            out += replacement(match, ns)
            cursor = NSMaxRange(match.range)
        }
        out += ns.substring(from: cursor)
        return out
    }

    private static func group(_ match: NSTextCheckingResult, _ index: Int, in ns: NSString) -> String? {
        let range = match.range(at: index)
        return range.location == NSNotFound ? nil : ns.substring(with: range)
    }

    // MARK: - Character normalisation

    private static let quoteMap: [Unicode.Scalar: Unicode.Scalar] = [
        "\u{2018}": "'", "\u{2019}": "'", "\u{201A}": "'", "\u{201B}": "'", "\u{2032}": "'",
        "\u{201C}": "\"", "\u{201D}": "\"", "\u{201E}": "\"", "\u{201F}": "\"", "\u{2033}": "\"",
    ]

    private static func straightenQuotes(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            out.append(quoteMap[scalar] ?? scalar)
        }
        return String(out)
    }

    private static let wsRunRE = regex(ws + "+")

    /// Join lines, collapse whitespace, straighten quotes.
    private static func normalise(_ text: String) -> String {
        let straight = straightenQuotes(text)
        let collapsed = wsRunRE.stringByReplacingMatches(
            in: straight, range: fullRange(straight), withTemplate: " "
        )
        return pyStrip(collapsed)
    }

    // MARK: - Helpers

    /// A "word" boundary that treats apostrophes and hyphens as part of the
    /// word, so "uh-huh", "uh-oh" and "um's" are never touched.
    private static let wordish = wordClass(adding: "'\\-")
    private static let notWordishBefore = "(?<!" + wordish + ")"
    private static let notWordishAfter = "(?!" + wordish + ")"

    private static func isSentenceEnd(_ unit: unichar) -> Bool {
        unit == 0x2E || unit == 0x21 || unit == 0x3F // . ! ?
    }

    /// `isPySpace` for a UTF-16 unit. Every Python whitespace code point is in
    /// the BMP and no surrogate is whitespace, so unit-wise tests are exact.
    private static func isPySpace(_ unit: unichar) -> Bool {
        whitespaceRanges.contains { $0.contains(UInt32(unit)) }
    }

    /// The end of `before.rstrip()`, where `before` is `ns[..<end]`.
    private static func rstrippedEnd(_ ns: NSString, _ end: Int) -> Int {
        var end = end
        while end > 0 && isPySpace(ns.character(at: end - 1)) {
            end -= 1
        }
        return end
    }

    /// Python `_starts_sentence(before)` for `before = ns[..<end]`.
    private static func startsSentence(_ ns: NSString, before end: Int) -> Bool {
        let stripped = rstrippedEnd(ns, end)
        return stripped == 0 || isSentenceEnd(ns.character(at: stripped - 1))
    }

    /// Python `_current_sentence(before)`: the part of `before = ns[..<end]`
    /// that belongs to the sentence still open.
    private static func currentSentence(_ ns: NSString, before end: Int) -> String {
        let stripped = rstrippedEnd(ns, end)
        var cut = stripped - 1
        while cut >= 0 && !isSentenceEnd(ns.character(at: cut)) {
            cut -= 1
        }
        return pyStrip(ns.substring(with: NSRange(location: cut + 1, length: stripped - cut - 1)))
    }

    /// Sentence openers whose comma is real punctuation ("So, um, I think" ->
    /// "So, I think"). After anything else the commas around a removed filler
    /// were only there for the pause ("I went, um, to the store" -> "I went to
    /// the store").
    private static let openers: Set<String> = [
        "so", "yes", "yeah", "yep", "no", "nope", "okay", "ok", "well", "right",
        "alright", "now", "and", "but", "oh", "sure", "also", "anyway", "honestly",
        "actually", "look", "see", "hey", "hi", "hello", "then", "first", "plus",
        "still", "again", "wait", "fine", "cool", "great", "thanks",
    ]

    /// True when the open sentence so far (`ns[..<end]`) is a single opener word.
    private static func singleWordOpener(_ ns: NSString, before end: Int) -> Bool {
        let current = pyStrip(pyRStrip(currentSentence(ns, before: end)) { $0 == "," })
        guard let lowered = pyLowerASCII(current) else { return false }
        return openers.contains(lowered)
    }

    /// What replaces ", <removed>, " in the middle of a sentence that opens
    /// with `ns[..<end]`.
    private static func parentheticalJoin(_ ns: NSString, before end: Int) -> String {
        singleWordOpener(ns, before: end) ? ", " : " "
    }

    // MARK: - 1. Hesitation fillers: um, uh, uhm, er, erm (and stretched spellings)

    /// "err" (two r's) is a real verb ("to err"), so it is not matched; "errr" is.
    /// Python: `(?:u+m+|u+h+m*|e+r+m+|er|er{3,}|e{2,}r+)`, case-insensitive.
    private static let fillerWord: String = {
        let u = ci("u"), m = ci("m"), h = ci("h"), e = ci("e"), r = ci("r")
        return "(?:\(u)+\(m)+|\(u)+\(h)+\(m)*|\(e)+\(r)+\(m)+|\(e)\(r)|\(e)\(r){3,}|\(e){2,}\(r)+)"
    }()

    /// Groups: 1 = leading comma (`lc`), 2 = filler (`f`), 3 = trailing punctuation (`tp`).
    private static let fillerRE = regex(
        "(," + ws + "*)?" + notWordishBefore + "(" + fillerWord + ")" + notWordishAfter
            + "(" + ws + "*(?:\\.\\.\\.|\u{2026}|,|[.!?]+))?"
    )

    private static func fillerReplacement(_ match: NSTextCheckingResult, in ns: NSString) -> String {
        let start = match.range.location
        // Python: after = s[m.end():].strip(); only its emptiness matters.
        var afterIndex = NSMaxRange(match.range)
        while afterIndex < ns.length && isPySpace(ns.character(at: afterIndex)) {
            afterIndex += 1
        }
        let afterIsEmpty = afterIndex == ns.length
        let tp = pyStrip(group(match, 3, in: ns) ?? "")
        let hasLeadingComma = match.range(at: 1).location != NSNotFound
        let isTerminator = !tp.isEmpty && !same(tp, "...") && !same(tp, "\u{2026}") && !same(tp, ",")

        if startsSentence(ns, before: start) && !hasLeadingComma {
            // Filler opens a sentence ("Um, so ..." / "Um." on its own):
            // drop it together with the comma or full stop that follows it.
            return rstrippedEnd(ns, start) == 0 ? "" : " "
        }
        if isTerminator || (tp.isEmpty && afterIsEmpty) {
            // Filler ends the sentence ("I think, um."): keep the full stop only.
            return tp
        }
        if hasLeadingComma {
            // ", um," / ", um" in the middle of a sentence.
            return parentheticalJoin(ns, before: start)
        }
        // "the um thing" / "the um, thing"
        return " "
    }

    /// Code units the filler pattern can consume: comma, whitespace, the
    /// filler letters and the trailing punctuation.
    private static func fillerCanConsume(_ unit: unichar) -> Bool {
        switch unit {
        case 0x2C, 0x2E, 0x21, 0x3F, 0x2026: // , . ! ? …
            return true
        case 0x55, 0x75, 0x4D, 0x6D, 0x48, 0x68, 0x45, 0x65, 0x52, 0x72: // U u M m H h E e R r
            return true
        default:
            return isPySpace(unit)
        }
    }

    /// Python re-runs `subn(..., count=1)` from the start of the text on every
    /// pass. Searching again from the start is quadratic on long dictations,
    /// so each pass resumes where the result is provably the same: a match
    /// attempt can only read past position p if everything it read before p
    /// was consumable by the pattern, so attempts that start before the run of
    /// consumable units ending at the previous match start (p) see only the
    /// unchanged prefix and fail exactly as they did on the previous pass.
    /// Transparent bounds let the lookbehind see the unit before the resume
    /// point, as a search from 0 would.
    private static func removeHesitations(_ text: String) -> String {
        var ns = NSString(string: text)
        var resumeAt = 0
        for _ in 0..<200 { // one filler per pass; the context changes each time
            guard let match = fillerRE.firstMatch(
                in: ns as String,
                options: .withTransparentBounds,
                range: NSRange(location: resumeAt, length: ns.length - resumeAt)
            ) else {
                break
            }
            let replacement = fillerReplacement(match, in: ns)
            ns = ns.replacingCharacters(in: match.range, with: replacement) as NSString
            resumeAt = match.range.location
            while resumeAt > 0 && fillerCanConsume(ns.character(at: resumeAt - 1)) {
                resumeAt -= 1
            }
        }
        return ns as String
    }

    // MARK: - 2. Interjection fillers, only when clearly set off by punctuation

    private static let likeStartRE = regex("(^|[.!?]" + ws + "+)" + ci("like") + "," + ws + "*")

    /// "basically" only when punctuation sets it off: "Basically, ...",
    /// "So basically, ...", ", basically, " and ", basically."
    private static let basicallyStartRE = regex(
        "(^|[.!?]" + ws + "+)((?:" + ["so", "and", "but", "okay", "ok", "well"].map(ci).joined(separator: "|")
            + ")" + ws + "+)?" + ci("basically") + "," + ws + "*"
    )
    private static let basicallyEndRE = regex("," + ws + "*" + ci("basically") + ws + "*(?=[.!?])")

    /// Quantities after ", like," mean "approximately" and carry meaning:
    /// "it was, like, ten people" is left alone.
    private static let quantity: String = {
        let words = [
            "a few", "a couple", "a hundred", "a thousand", "half", "maybe",
            "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
            "eleven", "twelve", "fifteen", "twenty", "thirty", "forty", "fifty", "hundred",
            "thousand", "million", "billion",
        ]
        return "(?:\\p{Nd}|" + words.map { ciWords($0) + notWordAfter }.joined(separator: "|") + ")"
    }()

    private static let parentheticals: [NSRegularExpression] = [
        regex("," + ws + "*" + ciWords("you know") + ws + "*," + ws + "*"),
        regex("," + ws + "*" + ci("like") + ws + "*,(?!" + ws + "*" + quantity + ")" + ws + "*"),
        regex("," + ws + "*" + ci("basically") + ws + "*," + ws + "*"),
    ]

    private static func removeInterjections(_ text: String) -> String {
        var text = substituteAll(likeStartRE, in: text) { match, ns in group(match, 1, in: ns) ?? "" }
        text = substituteAll(basicallyStartRE, in: text) { match, ns in
            (group(match, 1, in: ns) ?? "") + (group(match, 2, in: ns) ?? "")
        }
        text = substituteAll(basicallyEndRE, in: text) { _, _ in "" }
        for pattern in parentheticals {
            for _ in 0..<100 {
                let ns = text as NSString
                guard let match = pattern.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
                    break
                }
                text = ns.substring(to: match.range.location)
                    + parentheticalJoin(ns, before: match.range.location)
                    + ns.substring(from: NSMaxRange(match.range))
            }
        }
        return text
    }

    // MARK: - 3. Immediately repeated words ("the the" -> "the")

    /// Only words that are never legitimately doubled in English. Deliberately
    /// excluded: had, that, is, do, in, on, you, so, my, very ... ("had had",
    /// "that that", "what it is is", "come in in five", "so so", "my my").
    static let duplicableWords = [
        "the", "a", "an", "i", "and", "of", "to", "for", "with", "but", "or",
        "if", "we", "they", "he", "she", "it", "this",
    ]

    /// Python: `(?<![\w'\-])(the|a|...)(?:,?\s+\1)+(?![\w'\-])`, case-insensitive.
    /// The case-insensitive backreference `\1` accepts a code point when its
    /// Python `lower()` equals that of the captured one. For the letters used
    /// here that splits "i" into {I, i, U+0130} and {U+0131}, and "s" into
    /// {S, s} and {U+017F}; every other letter is just its two ASCII cases.
    /// So each word is expanded into one alternative per combination of those
    /// classes, in the Python alternation order (variants of one word are
    /// mutually exclusive, so their order does not matter).
    private static let repeatRE: NSRegularExpression = {
        func classes(_ scalar: Unicode.Scalar) -> [String] {
            switch scalar {
            case "i": return ["[Ii\\x{130}]", "\\x{131}"]
            case "s": return ["[Ss]", "\\x{17F}"]
            case "k": return ["[Kk\\x{212A}]"]
            default: return ["[" + String(scalar).uppercased() + String(scalar) + "]"]
            }
        }
        var alternatives: [String] = []
        for word in duplicableWords {
            var variants = [""]
            for scalar in word.unicodeScalars {
                variants = variants.flatMap { prefix in classes(scalar).map { prefix + $0 } }
            }
            alternatives += variants.map { $0 + "(?:,?" + ws + "+" + $0 + ")+" }
        }
        // The leading lookahead only lists the possible first letters, so ICU
        // can skip most positions quickly; it does not change what matches.
        let firstLetters = "(?=[TtAaIi\\x{130}\\x{131}OoFfWwBbHhSs\\x{17F}])"
        return regex(
            firstLetters + notWordishBefore + "(?:" + alternatives.joined(separator: "|") + ")" + notWordishAfter
        )
    }()

    private static func collapseRepeats(_ text: String) -> String {
        substituteAll(repeatRE, in: text) { match, ns in
            // The replacement is the first occurrence (Python's group 1): the
            // match up to its first comma or whitespace.
            let matched = ns.substring(with: match.range)
            let first = matched.unicodeScalars.prefix { $0 != "," && !isPySpace($0) }
            return String(String.UnicodeScalarView(first))
        }
    }

    // MARK: - 4. Restarts: "if they gave you, if they trained it on" -> "if they trained it on"

    private static let tokenRE = regex("[A-Za-z0-9]+(?:['\\-][A-Za-z0-9]+)*|[^" + wsBody + "A-Za-z0-9]")

    static let restartMinMatch = 2      // at least the first two words must repeat
    static let restartMaxMatch = 3      // a longer repeated opening is deliberate parallelism
    static let restartMaxAbandoned = 3  // words abandoned after the repeated opening

    private struct Token {
        let range: NSRange
        /// Python `_is_word`: the token's first code point is alphanumeric.
        let isWord: Bool
        let isComma: Bool
    }

    private static func tokens(_ ns: NSString) -> [Token] {
        var result: [Token] = []
        tokenRE.enumerateMatches(in: ns as String, range: NSRange(location: 0, length: ns.length)) { match, _, _ in
            guard let range = match?.range else { return }
            let first = ns.character(at: range.location)
            let isWord: Bool
            if first < 0x80 {
                // An ASCII token: a run of [A-Za-z0-9'-] or one punctuation mark.
                isWord = (first >= 0x30 && first <= 0x39) || (first >= 0x41 && first <= 0x5A)
                    || (first >= 0x61 && first <= 0x7A)
            } else {
                // One non-ASCII code point (the second alternative).
                isWord = ns.substring(with: range).unicodeScalars.first.map(pyIsAlnum) ?? false
            }
            result.append(Token(range: range, isWord: isWord, isComma: range.length == 1 && first == 0x2C))
        }
        return result
    }

    /// Python `token.lower()`, as code points.
    private static func lowered(_ token: Token, in ns: NSString) -> [Unicode.Scalar] {
        let text = ns.substring(with: token.range)
        if ns.character(at: token.range.location) < 0x80 {
            // ASCII tokens are all-ASCII.
            return text.unicodeScalars.map { ("A"..."Z").contains($0) ? Unicode.Scalar($0.value + 0x20)! : $0 }
        }
        return Array(text.lowercased().unicodeScalars)
    }

    /// Return (start, end) of the abandoned fragment plus its comma, or nil.
    private static func findRestart(_ ns: NSString) -> (Int, Int)? {
        let toks = tokens(ns)
        for (commaIndex, token) in toks.enumerated() where token.isComma {
            let right = toks[(commaIndex + 1)...].prefix { $0.isWord }
            let left = Array(toks[..<commaIndex].reversed().prefix { $0.isWord }.reversed())
            if right.count < restartMinMatch || left.count < restartMinMatch {
                continue
            }
            // A fragment is at most left.count words, so only that many right
            // words are ever compared.
            let rightWords = right.prefix(left.count).map { lowered($0, in: ns) }
            let leftWords = left.map { lowered($0, in: ns) }
            // Prefer the shortest abandoned fragment (closest to the comma).
            for j in stride(from: left.count - restartMinMatch, through: 0, by: -1) {
                let fragmentCount = left.count - j
                var k = 0
                while k < fragmentCount && k < rightWords.count && leftWords[j + k] == rightWords[k] {
                    k += 1
                }
                if k < restartMinMatch {
                    continue
                }
                let tail = fragmentCount - k
                let ok: Bool
                if tail == 0 {
                    // Pure repetition ("I think that, I think that we"); the
                    // restart must carry on past the repeated words.
                    ok = right.count > k
                } else {
                    ok = k <= restartMaxMatch && tail <= restartMaxAbandoned && right.count > fragmentCount
                }
                if ok {
                    return (left[j].range.location, right[right.startIndex].range.location)
                }
            }
        }
        return nil
    }

    private static func removeRestarts(_ text: String) -> String {
        var ns = NSString(string: text)
        for _ in 0..<20 {
            guard let (start, end) = findRestart(ns) else { break }
            ns = ns.replacingCharacters(in: NSRange(location: start, length: end - start), with: "") as NSString
        }
        return ns as String
    }

    // MARK: - 5. Punctuation, spacing and capitalisation

    private static let abbreviations: Set<String> = [
        "e.g", "i.e", "etc", "vs", "mr", "mrs", "ms", "dr", "st", "approx", "cf",
    ]

    private static let tidyRules: [(NSRegularExpression, String)] = [
        (regex(ws + "+"), " "),
        (regex(ws + "+([,.!?;:])"), "$1"),               // "word ," -> "word,"
        (regex(",(" + ws + "*,)+"), ","),                 // ",," / ", ," -> ","
        (regex(",(" + ws + "*)(?=[.!?])"), ""),           // ",." -> "."
        (regex("^[" + wsBody + ",;:]+"), ""),             // leading comma
        (regex("([.!?])(" + ws + "*[,;:])+"), "$1"),      // ". ," -> "."
    ]

    private static func tidyPunctuation(_ text: String) -> String {
        let mutable = NSMutableString(string: text)
        for (pattern, template) in tidyRules {
            _ = pattern.replaceMatches(
                in: mutable, range: NSRange(location: 0, length: mutable.length), withTemplate: template
            )
        }
        return pyStrip(mutable as String)
    }

    /// Python `_capitalise_word_at`: if `[A-Za-z][A-Za-z'\-]*` matches at
    /// `index`, upper-case its first letter, unless the word is mixed-case
    /// (iPhone, eBay) or already capitalised.
    private static func capitaliseWord(_ text: NSMutableString, at index: Int) {
        guard index < text.length else { return }
        let first = text.character(at: index)
        guard first >= 0x61 && first <= 0x7A else { return } // a-z
        var next = index + 1
        while next < text.length {
            let unit = text.character(at: next)
            if unit >= 0x41 && unit <= 0x5A { // A-Z later in the word: mixed case
                return
            }
            guard (unit >= 0x61 && unit <= 0x7A) || unit == 0x27 || unit == 0x2D else { break } // a-z ' -
            next += 1
        }
        text.replaceCharacters(
            in: NSRange(location: index, length: 1),
            with: String(Character(Unicode.Scalar(UInt8(first - 0x20))))
        )
    }

    private static let sentenceBreakRE = regex("([^" + wsBody + "]*)([.!?])" + ws + "+(?=[a-z])")

    private static func capitaliseSentences(_ text: String) -> String {
        let mutable = NSMutableString(string: text)
        capitaliseWord(mutable, at: 0)
        let snapshot = NSString(string: mutable as String)
        for match in sentenceBreakRE.matches(in: snapshot as String, range: NSRange(location: 0, length: snapshot.length)) {
            let previousWord = snapshot.substring(with: match.range(at: 1))
            let isFullStop = snapshot.character(at: match.range(at: 2).location) == 0x2E
            // Python: prev = previousWord.lower().rstrip(".")
            let previousStripped = pyRStrip(previousWord) { $0 == "." }
            let isAbbreviation = pyLowerASCII(previousStripped).map(abbreviations.contains) ?? false
            if isFullStop && (
                isAbbreviation || previousWord.unicodeScalars.contains(".")
                    || pyLowerLength(previousStripped) == 1
                    || previousWord.unicodeScalars.reversed().prefix(2).elementsEqual([".", "."])
            ) {
                continue
            }
            // Capitalising is length-preserving, so the match offsets stay valid.
            capitaliseWord(mutable, at: NSMaxRange(match.range))
        }
        return mutable as String
    }

    private static let asciiAlnumRE = regex("[A-Za-z0-9]")
}
