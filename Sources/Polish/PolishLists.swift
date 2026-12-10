import Foundation

/// Spoken lists, found by code rather than left to the model's judgment:
/// "one, … two, … three, …", "first … second … third", "number one …", or
/// "bullet … bullet …". Polish gets a concrete note ("The speaker listed 3
/// items …") right above the transcript, the reply is checked for the list,
/// and when the model still wrote prose the code writes the list itself by
/// splitting at the spoken markers. Pure; the test runner compiles this file.
///
/// A marker counts only at the start of a clause (after punctuation, "and",
/// "then", "number", or a word like "things" that announces a list, or
/// followed by its own comma), the markers must come in order from the first,
/// and every item must have words. So "I have one idea and two problems",
/// "one or two" and a count of "one, two, three" are not lists.
enum PolishLists {
    enum Kind: Equatable {
        case numbered
        case bulleted
    }

    struct Found: Equatable {
        let kind: Kind
        let count: Int
    }

    /// One spoken marker and where it sits in the text (UTF-16 offsets).
    struct Marker: Equatable {
        let value: Int
        let range: NSRange
    }

    // MARK: - Finding

    /// The list spoken in `text`, if any.
    static func find(in text: String) -> Found? {
        markers(in: text).map { Found(kind: $0.kind, count: $0.markers.count) }
    }

    /// The markers of the list in `text`, in order, and its kind.
    static func markers(in text: String) -> (kind: Kind, markers: [Marker])? {
        let tokens = tokenize(text)
        var best: (kind: Kind, markers: [Marker])?
        for family in Family.allCases {
            guard let chain = chain(family, tokens, text as NSString) else { continue }
            if chain.count > (best?.markers.count ?? 1) { best = (family == .bullet ? .bulleted : .numbered, chain) }
        }
        return best
    }

    private enum Family: CaseIterable { case cardinal, ordinal, bullet }

    private struct Token {
        let lower: String
        let range: NSRange
        /// The text between the previous word and this one ("", ", ", ". ").
        let before: String
        /// The text between this word and the next.
        let after: String
    }

    private static let cardinals = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8,
                                    "nine": 9, "ten": 10]
    private static let ordinals = ["first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7,
                                   "eighth": 8, "ninth": 9, "tenth": 10, "firstly": 1, "secondly": 2, "thirdly": 3]
    /// Words after which a marker starts a clause.
    private static let joiners: Set<String> = ["and", "then", "number", "also", "plus", "next"]
    /// Words that make "bullet point" a thing talked about, not a marker
    /// ("half of the second line on the bullet point").
    private static let determiners: Set<String> = ["the", "a", "this", "that", "each", "every", "one", "my", "your",
                                                   "these", "those", "first", "second", "last", "next", "of"]
    /// Words that announce a list ("three things: one …").
    private static let announcers: Set<String> = [
        "things", "items", "points", "notes", "questions", "reasons", "steps", "ideas", "options", "list", "issues",
        "changes", "tasks", "bugs", "comments", "thoughts", "problems", "parts", "goals", "priorities", "fixes",
    ]

    private static func value(_ token: Token, _ family: Family) -> Int? {
        switch family {
        case .cardinal: return cardinals[token.lower] ?? Int(token.lower).flatMap { (1...10).contains($0) ? $0 : nil }
        case .ordinal: return ordinals[token.lower]
        case .bullet: return token.lower == "bullet" ? 0 : nil
        }
    }

    /// The longest run of markers 1, 2, 3 … (or bullets) at clause starts,
    /// each item with words; nil when there is no list. A marker in the
    /// middle may run on without punctuation ("one finish the deck two send
    /// the invoice") when the speaker announced that many ("three things").
    private static func chain(_ family: Family, _ tokens: [Token], _ text: NSString) -> [Marker]? {
        var candidates: [(index: Int, value: Int, starts: Bool, strong: Bool)] = []
        for (index, token) in tokens.enumerated() {
            guard let value = value(token, family) else { continue }
            let previous = index > 0 ? tokens[index - 1].lower : nil
            let afterPunctuation = index == 0 || token.before.rangeOfCharacter(from: clauseMarks) != nil
            let ownComma = token.after.hasPrefix(",") || token.after.hasPrefix(":") || token.after.hasPrefix(".")
                || token.after.hasPrefix(")")
            let afterNumber = previous == "number" || previous == "step"
            let bulletPoint = family == .bullet && index + 1 < tokens.count && tokens[index + 1].lower.hasPrefix("point")
                && !(previous.map { determiners.contains($0) } ?? false)
            // A marker's own comma makes it a strong marker, never a clause
            // start by itself: "stop calling them chunk one, chunk two" is
            // not a list.
            let starts = afterPunctuation || afterNumber || bulletPoint
                || previous.map { joiners.contains($0) || announcers.contains($0) } == true
            candidates.append((index, value, starts, ownComma || afterNumber || bulletPoint))
        }
        func run(_ loose: Bool) -> [(index: Int, value: Int, starts: Bool, strong: Bool)] {
            var chain: [(index: Int, value: Int, starts: Bool, strong: Bool)] = []
            for marker in candidates {
                let next = (chain.last?.value ?? 0) + 1
                if marker.starts || (loose && !chain.isEmpty), family == .bullet || marker.value == next {
                    // Each item needs words: the marker must not follow the last one directly.
                    if let last = chain.last, wordsBetween(last.index, marker.index, family, tokens) == 0 { continue }
                    chain.append(marker)
                } else if marker.starts, family != .bullet, marker.value == 1, chain.count < 2 {
                    chain = [marker]
                }
            }
            return chain
        }
        var chain = run(false)
        let loose = run(true)
        if loose.count > chain.count, let first = loose.first, announced(before: first.index, tokens) == loose.count {
            chain = loose
        }
        guard chain.count >= 2, let last = chain.last, wordsBetween(last.index, tokens.count, family, tokens) > 0 else {
            return nil
        }
        // "one … two" and "first of all … second of all" happen in speech by
        // chance; two markers make a list only when both are said as markers
        // ("One, …", "number two", "Second, …") or two were announced.
        if family != .bullet, chain.count == 2, !chain.allSatisfy(\.strong),
           announced(before: chain[0].index, tokens) != 2 { return nil }
        return chain.map { marker in
            var range = tokens[marker.index].range
            if family == .bullet, marker.index + 1 < tokens.count, tokens[marker.index + 1].lower.hasPrefix("point") {
                range = NSUnionRange(range, tokens[marker.index + 1].range)
            }
            return Marker(value: marker.value, range: range)
        }
    }

    /// How many items the speaker said were coming, just before the first
    /// marker ("three things", "two quick questions", "a couple of notes").
    private static func announced(before index: Int, _ tokens: [Token]) -> Int? {
        for back in tokens[max(0, index - 4)..<index].reversed() {
            if let count = cardinals[back.lower] { return count }
            if back.lower == "couple" { return 2 }
        }
        return nil
    }

    /// Words strictly between two marker tokens, not counting a bullet's "point".
    private static func wordsBetween(_ from: Int, _ to: Int, _ family: Family, _ tokens: [Token]) -> Int {
        var count = max(0, to - from - 1)
        if family == .bullet, from + 1 < tokens.count, tokens[from + 1].lower.hasPrefix("point") { count -= 1 }
        if to < tokens.count, ["number", "step"].contains(tokens[to - 1].lower), to - 1 > from { count -= 1 }
        return max(0, count)
    }

    private static let clauseMarks = CharacterSet(charactersIn: ".,;:!?\n\u{2014}\u{2013}")
    private static let wordPattern = try! NSRegularExpression(pattern: "[\\p{L}\\p{N}]+(?:['\u{2019}][\\p{L}]+)*")

    private static func tokenize(_ text: String) -> [Token] {
        let ns = text as NSString
        let matches = wordPattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
        return matches.enumerated().map { index, match in
            let start = index > 0 ? NSMaxRange(matches[index - 1].range) : 0
            let end = index + 1 < matches.count ? matches[index + 1].range.location : ns.length
            return Token(lower: ns.substring(with: match.range).lowercased(), range: match.range,
                         before: ns.substring(with: NSRange(location: start, length: match.range.location - start)),
                         after: ns.substring(with: NSRange(location: NSMaxRange(match.range), length: end - NSMaxRange(match.range))))
        }
    }

    // MARK: - The note, and checking the reply

    /// The list in a transcript Polish will see in one piece; nil for a
    /// long dictation, whose pieces would each get the note.
    static func forTranscript(_ text: String) -> Found? {
        PolishText.whitespaceTokens(text).count > PolishPrompt.chunkWords ? nil : find(in: text)
    }

    /// The model's reply is a rewrite without the list: ask once more. A
    /// message written on request is never a list to fix.
    static func needsAnotherTry(_ found: Found, reply: String) -> Bool {
        PolishPrompt.composedMessage(reply) == nil && !isWritten(found, in: PolishPrompt.cleanedReply(reply))
    }

    /// What the model is told, right above the transcript.
    static func note(_ found: Found, again: Bool = false) -> String {
        let lines = (1...min(found.count, 3)).map { found.kind == .numbered ? "\($0). …" : "- …" }.joined(separator: " / ")
        let shape = found.kind == .numbered ? "a numbered list" : "a bulleted list"
        var note = "The speaker listed \(found.count) items. Write them as \(shape), one item per line (\(lines)), "
            + "each item cleaned up; anything said before the list stays above it."
        if again { note += " Use exactly \(found.count) list lines." }
        return note
    }

    /// Whether `reply` has the list: `count` lines numbered 1 to `count` (or
    /// `count` lines starting "- " or "• ").
    static func isWritten(_ found: Found, in reply: String) -> Bool {
        let lines = reply.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        switch found.kind {
        case .numbered:
            var next = 1
            for line in lines where line.hasPrefix("\(next). ") || line.hasPrefix("\(next)) ") { next += 1 }
            return next > found.count
        case .bulleted:
            return lines.filter { $0.hasPrefix("- ") || $0.hasPrefix("\u{2022} ") }.count >= found.count
        }
    }

    // MARK: - Writing it in code

    /// `text` with its spoken list written as one: any words before the list
    /// on their own line (ending in a colon), then one line per item, its
    /// marker taken out and its first letter a capital. Nil when `text` has
    /// no list to split.
    static func written(_ text: String) -> String? {
        guard let (kind, markers) = markers(in: text) else { return nil }
        let ns = text as NSString
        var intro = ns.substring(to: markers[0].range.location)
        intro = trimmedTail(intro, dropping: ["and", "then", "number", "also", "plus", "next"])
        var items: [String] = []
        for (index, marker) in markers.enumerated() {
            let start = NSMaxRange(marker.range)
            let end = index + 1 < markers.count ? markers[index + 1].range.location : ns.length
            var item = ns.substring(with: NSRange(location: start, length: end - start))
            item = item.replacingOccurrences(of: "^[\\s,.:;)\\-\u{2014}\u{2013}]+", with: "", options: .regularExpression)
            item = trimmedTail(item, dropping: index + 1 < markers.count ? ["and", "then", "number", "also", "plus", "next"] : [])
            guard let first = item.first else { return nil }
            items.append(first.uppercased() + item.dropFirst())
        }
        let lines = items.enumerated().map { kind == .numbered ? "\($0.offset + 1). \($0.element)" : "- \($0.element)" }
        guard !intro.isEmpty else { return lines.joined(separator: "\n") }
        if let last = intro.last, ".,;".contains(last) { intro.removeLast() }
        if intro.last != ":" && intro.last != "?" && intro.last != "!" { intro += ":" }
        return intro + "\n" + lines.joined(separator: "\n")
    }

    /// Text with trailing spaces and commas gone, and a trailing joining word
    /// ("and", "then") taken off.
    private static func trimmedTail(_ text: String, dropping joiners: Set<String>) -> String {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while true {
            while let last = text.last, ",;\u{2014}\u{2013}-".contains(last) || last.isWhitespace { text.removeLast() }
            guard let space = text.lastIndex(where: { $0.isWhitespace }) else {
                if joiners.contains(text.lowercased()) { text = "" }
                return text
            }
            let word = text[text.index(after: space)...].lowercased()
            guard joiners.contains(word) else { return text }
            text = String(text[..<space])
        }
    }
}
