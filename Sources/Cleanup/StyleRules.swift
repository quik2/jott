import Foundation
import NaturalLanguage

/// Finds proper names (people, places, organisations) in a text, so a very
/// casual style does not lowercase them. A protocol so tests can inject a
/// deterministic fake.
protocol NameRecognizing {
    func nameRanges(in text: String) -> [Range<String.Index>]
}

/// Apple's on-device `NLTagger` (`.nameType`). No network.
struct SystemNameRecognizer: NameRecognizing {
    func nameRanges(in text: String) -> [Range<String.Index>] {
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        let nameTags: Set<NLTag> = [.personalName, .placeName, .organizationName]
        var ranges: [Range<String.Index>] = []
        tagger.enumerateTags(
            in: text.startIndex..<text.endIndex,
            unit: .word,
            scheme: .nameType,
            options: [.omitWhitespace, .omitPunctuation, .joinNames]
        ) { tag, range in
            if let tag, nameTags.contains(tag) { ranges.append(range) }
            return true
        }
        return ranges
    }
}

/// Restyles cleaned dictation for the kind of app it goes into. Deterministic,
/// on-device, and it only ever changes punctuation and letter case: the words
/// themselves are never added, dropped or reordered (`sameWords`).
enum StyleRules {
    /// One-word openers whose following comma the casual styles drop.
    static let openers: Set<String> = [
        "hey", "hi", "hello", "yeah", "yes", "yep", "no", "nope", "ok", "okay",
        "oh", "well", "so", "sure", "thanks", "lol", "haha",
    ]

    /// Abbreviations whose final dot is not the end of a sentence (and is
    /// never dropped). Lowercase. Single-letter initials ("J.", "U.S.") are
    /// recognised by shape.
    static let abbreviations: Set<String> = [
        "etc.", "a.m.", "p.m.", "e.g.", "i.e.", "vs.", "mr.", "mrs.", "ms.", "dr.", "jr.", "sr.", "st.",
    ]

    /// The sentence the style picker shows, in each style.
    static let exampleSentence = "Hey, are you free for lunch tomorrow? Let's do 12 if that works for you."

    /// The example for `style`, through the same engine the pipeline uses.
    static func example(for style: DictationStyle, names: NameRecognizing = SystemNameRecognizer()) -> String {
        apply(style, to: exampleSentence, dictionary: [], names: names)
    }

    /// `protected`: character offsets of text that must come out exactly as
    /// it went in (a Replacement's `written`); no edit lands inside them.
    static func apply(
        _ style: DictationStyle,
        to text: String,
        dictionary: [String] = [],
        protected: [Range<Int>] = [],
        names: NameRecognizing = SystemNameRecognizer()
    ) -> String {
        styled(style, to: text, dictionary: dictionary, protected: protected, names: names).text
    }

    /// `apply`, also saying where each protected text is in the result, for
    /// the step after Style (the texting style's switches). Style deletes
    /// characters (a comma, the final full stop), so the ranges move.
    static func styled(
        _ style: DictationStyle,
        to text: String,
        dictionary: [String] = [],
        protected: [Range<Int>] = [],
        names: NameRecognizing = SystemNameRecognizer()
    ) -> ReplacementRules.Output {
        let unchanged = ReplacementRules.Output(text: text, protected: protected)
        guard style != .formal else { return unchanged }
        let chars = Array(text)
        guard !chars.isEmpty, protected.allSatisfy({ $0.lowerBound >= 0 && $0.upperBound <= chars.count }) else {
            return unchanged
        }

        // Offset -> replacement ("" deletes the character).
        var edits: [Int: String] = [:]
        let starts = sentenceStarts(in: chars)

        for start in starts {
            guard let word = firstWord(in: chars, from: start) else { continue }
            dropOpenerComma(chars, word: word, into: &edits)
        }
        dropFinalFullStop(chars, into: &edits)

        if style == .veryCasual {
            var nameOffsets: [Range<Int>]?
            for start in starts {
                guard let word = firstWord(in: chars, from: start) else { continue }
                if restoreDictionaryCasing(chars, at: word.lowerBound, dictionary: dictionary, into: &edits) { continue }
                guard let first = chars[word.lowerBound].unicodeScalars.first,
                      chars[word.lowerBound].isUppercase,
                      CharacterSet.letters.contains(first),
                      !keepsCapital(Array(chars[word]))
                else { continue }
                // An opener ("Hi", "Well", "So") is never a name, whatever the
                // recogniser says: it reads "Hi" as Hawaii.
                if openers.contains(String(chars[word].filter(\.isLetter)).lowercased()) {
                    edits[word.lowerBound] = chars[word.lowerBound].lowercased()
                    continue
                }
                if nameOffsets == nil {
                    nameOffsets = names.nameRanges(in: text).map {
                        text.distance(from: text.startIndex, to: $0.lowerBound)
                            ..< text.distance(from: text.startIndex, to: $0.upperBound)
                    }
                }
                if nameOffsets!.contains(where: { $0.overlaps(word) }) { continue }
                edits[word.lowerBound] = chars[word.lowerBound].lowercased()
            }
        }

        if !protected.isEmpty {
            edits = edits.filter { offset, _ in !protected.contains { $0.contains(offset) } }
        }

        var result = ""
        // Where each input character starts in the result, for the protected ranges.
        var moved: [Int] = []
        moved.reserveCapacity(chars.count)
        var length = 0
        for (offset, character) in chars.enumerated() {
            moved.append(length)
            if let replacement = edits[offset] {
                result += replacement
                length += replacement.count
            } else {
                result.append(character)
                length += 1
            }
        }
        // Safety net: a style may never change the words themselves.
        guard sameWords(text, result) else { return unchanged }
        // No edit lands inside a protected range, so each comes out whole and
        // only moves. Should characters merge at an edit (a combining mark),
        // the offsets would not hold: then nothing is restyled rather than
        // risk a protected text.
        let ranges = protected.map { range in
            let start = range.lowerBound < moved.count ? moved[range.lowerBound] : length
            return start..<start + range.count
        }
        let output = Array(result)
        let intact = output.count == length && zip(protected, ranges).allSatisfy { old, new in
            new.upperBound <= output.count && Array(chars[old]) == Array(output[new])
        }
        return intact ? ReplacementRules.Output(text: result, protected: ranges) : unchanged
    }

    /// The words (runs of letters and digits), case-folded, in order.
    static func words(_ text: String) -> [String] {
        var words: [String] = []
        var current = ""
        for character in text {
            if character.isLetter || character.isNumber {
                current.append(character)
            } else if !current.isEmpty {
                words.append(current.lowercased())
                current = ""
            }
        }
        if !current.isEmpty { words.append(current.lowercased()) }
        return words
    }

    static func sameWords(_ before: String, _ after: String) -> Bool {
        words(before) == words(after)
    }

    // MARK: - Sentences

    private static let terminators: Set<Character> = [".", "?", "!", "…"]
    private static let closers: Set<Character> = ["\"", "'", "”", "’", ")", "]", "»"]
    private static let openersPunctuation: Set<Character> = ["\"", "'", "“", "‘", "(", "[", "«"]

    /// Offsets where a sentence may begin: the start, after each line break,
    /// and after ".", "?", "!" or an ellipsis (with any closing quote or
    /// bracket) that is followed by whitespace. A dot inside a token (3.5,
    /// example.com) is never an end, nor the dot of a known abbreviation.
    private static func sentenceStarts(in chars: [Character]) -> [Int] {
        var starts: Set<Int> = [0]
        var i = 0
        while i < chars.count {
            let character = chars[i]
            if character.isNewline {
                starts.insert(i + 1)
            } else if terminators.contains(character) {
                var end = i
                while end + 1 < chars.count, terminators.contains(chars[end + 1]) { end += 1 }
                var after = end
                while after + 1 < chars.count, closers.contains(chars[after + 1]) { after += 1 }
                let followedBySpace = after + 1 == chars.count || chars[after + 1].isWhitespace
                let singleDot = character == "." && end == i
                if followedBySpace, !(singleDot && isAbbreviation(chars, dotAt: i)) {
                    starts.insert(after + 1)
                }
                i = end
            }
            i += 1
        }
        return starts.filter { $0 < chars.count }.sorted()
    }

    /// The first word of the sentence beginning at `start`, after whitespace
    /// and opening quotes or brackets: a run of non-whitespace characters.
    private static func firstWord(in chars: [Character], from start: Int) -> Range<Int>? {
        var p = start
        while p < chars.count, chars[p].isWhitespace || openersPunctuation.contains(chars[p]) { p += 1 }
        var q = p
        while q < chars.count, !chars[q].isWhitespace { q += 1 }
        return p < q ? p..<q : nil
    }

    /// The token that ends with the dot at `dotAt`, lowercased.
    private static func isAbbreviation(_ chars: [Character], dotAt: Int) -> Bool {
        var start = dotAt
        while start > 0, !chars[start - 1].isWhitespace, !openersPunctuation.contains(chars[start - 1]) { start -= 1 }
        let token = String(chars[start...dotAt]).lowercased()
        if abbreviations.contains(token) { return true }
        // Initials: "J." or "U.S." (single letters, each followed by a dot).
        let parts = Array(token)
        guard parts.count >= 2, parts.count % 2 == 0 else { return false }
        for (index, character) in parts.enumerated() {
            if index % 2 == 0 ? !character.isLetter : character != "." { return false }
        }
        return true
    }

    // MARK: - Casual

    private static func dropOpenerComma(_ chars: [Character], word: Range<Int>, into edits: inout [Int: String]) {
        guard word.count >= 2, chars[word.upperBound - 1] == "," else { return }
        let opener = String(chars[word.lowerBound..<(word.upperBound - 1)])
        guard opener.allSatisfy(\.isLetter), openers.contains(opener.lowercased()) else { return }
        edits[word.upperBound - 1] = ""
    }

    /// Only a single "." as the very last character: never "?", "!", an
    /// ellipsis, or the dot of an abbreviation or initial.
    private static func dropFinalFullStop(_ chars: [Character], into edits: inout [Int: String]) {
        guard let last = chars.lastIndex(where: { !$0.isWhitespace }), chars[last] == "." else { return }
        if last > 0, chars[last - 1] == "." { return }
        if isAbbreviation(chars, dotAt: last) { return }
        edits[last] = ""
    }

    // MARK: - Very casual

    /// "I" and its contractions, words with two or more capitals (NASA,
    /// McDonald), and addresses keep their capital.
    private static func keepsCapital(_ token: [Character]) -> Bool {
        let letters = String(token.filter { $0.isLetter || $0 == "'" || $0 == "’" })
            .replacingOccurrences(of: "’", with: "'")
        if ["I", "I'm", "I'll", "I've", "I'd"].contains(letters) { return true }
        if token.filter(\.isUppercase).count >= 2 { return true }
        let string = String(token)
        return string.contains("@") || string.contains("://")
    }

    /// A Dictionary word or phrase at the sentence start (any case) gets the
    /// Dictionary's own casing. Returns whether one matched.
    private static func restoreDictionaryCasing(
        _ chars: [Character],
        at start: Int,
        dictionary: [String],
        into edits: inout [Int: String]
    ) -> Bool {
        let entries = dictionary
            .map { Array($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }
        for entry in entries {
            let end = start + entry.count
            guard end <= chars.count else { continue }
            let candidate = String(chars[start..<end])
            guard candidate.lowercased() == String(entry).lowercased() else { continue }
            if end < chars.count, chars[end].isLetter || chars[end].isNumber { continue }
            for (offset, character) in entry.enumerated() where chars[start + offset] != character {
                edits[start + offset] = String(character)
            }
            return true
        }
        return false
    }
}
