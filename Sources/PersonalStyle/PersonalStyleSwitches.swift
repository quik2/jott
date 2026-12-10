import Foundation

/// The hint's word-level switches, carried out by fixed code after Polish
/// and the Style rules: the pronoun "I" in lower case or always capital,
/// contractions without their apostrophe or always with it, and the user's
/// habitual abbreviations ("right now" → "rn"). Each is a fixed substitution of the user's own habit, measured
/// from their messages; nothing here comes from a model. A replacement's
/// text and the Dictionary's words are never changed. Pure; the test
/// runner compiles this file.
enum PersonalStyleSwitches {
    /// `protected`: character offsets of text that must come out exactly as
    /// it went in (a replacement's `written`, after Style). `dictionary`:
    /// the Dictionary's words and phrases; wherever one appears (any case,
    /// whole words) it is left alone too.
    static func apply(_ text: String, hint: PersonalStyleHint, protected: [Range<Int>] = [],
                      dictionary: [String] = []) -> String {
        var edited = Edited(text: text, protected: utf16Ranges(protected, in: text) + dictionaryRanges(dictionary, in: text))
        if !hint.abbreviations.isEmpty {
            edited = abbreviate(edited, hint.abbreviations, lowercaseStart: hint.lowercaseStart == true)
        }
        // Apostrophes back before the pronoun ("im" → "i'm" → "I'm"); the
        // pronoun before they go ("I'm" → "i'm" → "im").
        if hint.dropApostrophes == false { edited = withApostrophes(edited) }
        if hint.lowercaseI == true { edited = lowercasePronoun(edited) }
        if hint.lowercaseI == false { edited = capitalPronoun(edited) }
        if hint.dropApostrophes == true { edited = withoutApostrophes(edited) }
        return edited.text
    }

    /// "I", "I'm", "I'll", "I'd", "I've" with a lower-case i.
    static func lowercasePronoun(_ text: String) -> String {
        lowercasePronoun(Edited(text: text, protected: [])).text
    }

    // MARK: - The switches

    /// The text so far and where its protected parts are (UTF-16, as
    /// `NSRegularExpression` counts).
    private struct Edited {
        var text: String
        var protected: [NSRange]
    }

    /// Each phrase written as the abbreviation the user uses most for it.
    /// Longer phrases first, so "thank you" becomes "ty" before "you" becomes "u".
    private static func abbreviate(_ edited: Edited, _ abbreviations: [PersonalStyleAbbreviation],
                                   lowercaseStart: Bool) -> Edited {
        var best: [String: PersonalStyleAbbreviation] = [:]
        for use in abbreviations {
            guard let expansion = use.expansion else { continue }
            if let current = best[expansion], current.count >= use.count { continue }
            best[expansion] = use
        }
        var result = edited
        for (expansion, use) in best.sorted(by: { $0.key.count != $1.key.count ? $0.key.count > $1.key.count : $0.key < $1.key }) {
            result = substitute(PersonalStyleFingerprinting.phrasePattern(expansion), in: result) { match, ns in
                let original = ns.substring(with: match.range)
                if !lowercaseStart, isSentenceStart(ns, at: match.range.location), original.first?.isUppercase == true {
                    return use.abbreviation.prefix(1).uppercased() + use.abbreviation.dropFirst()
                }
                return use.abbreviation
            }
        }
        return result
    }

    /// "don't" → "dont" for the contractions whose apostrophe-free spelling
    /// is not another word.
    private static func withoutApostrophes(_ edited: Edited) -> Edited {
        substitute(contraction, in: edited) { match, ns in
            let word = ns.substring(with: match.range)
            let bare = word.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\u{2019}", with: "")
            return PersonalStyleFingerprinting.contractions.contains(bare.lowercased()) ? bare : nil
        }
    }

    /// "dont" → "don't" for the contractions whose apostrophe-free spelling
    /// is not another word, keeping the first letter's case.
    private static func withApostrophes(_ edited: Edited) -> Edited {
        substitute(bareWord, in: edited) { match, ns in
            let word = ns.substring(with: match.range)
            let lower = word.lowercased()
            guard PersonalStyleFingerprinting.contractions.contains(lower), word.dropFirst() == lower.dropFirst() else {
                return nil
            }
            let cut: Int
            if lower == "im" || lower.hasSuffix("nt") || lower.hasSuffix("s") || lower.hasSuffix("m") { cut = 1 }
            else { cut = 2 }  // "re", "ve", "ll"
            return String(word.dropLast(cut)) + "'" + String(word.suffix(cut))
        }
    }

    private static func lowercasePronoun(_ edited: Edited) -> Edited {
        substitute(pronoun, in: edited) { _, _ in "i" }
    }

    /// "i", "i'm", "i'll", "i'd", "i've" with a capital I.
    private static func capitalPronoun(_ edited: Edited) -> Edited {
        substitute(lowerPronoun, in: edited) { _, _ in "I" }
    }

    // MARK: - Helpers

    /// Replaces each match of `pattern` that touches no protected text with
    /// what `replacement` returns for it (nil keeps it), and moves the
    /// protected ranges along with the text.
    private static func substitute(_ pattern: NSRegularExpression, in edited: Edited,
                                   _ replacement: (NSTextCheckingResult, NSString) -> String?) -> Edited {
        let ns = edited.text as NSString
        var output = ""
        var last = 0
        // (where an edit was, how much longer it made the text)
        var shifts: [(location: Int, delta: Int)] = []
        for match in pattern.matches(in: edited.text, range: NSRange(location: 0, length: ns.length)) {
            guard !edited.protected.contains(where: { NSIntersectionRange($0, match.range).length > 0 }),
                  let new = replacement(match, ns) else { continue }
            output += ns.substring(with: NSRange(location: last, length: match.range.location - last)) + new
            last = match.range.location + match.range.length
            shifts.append((match.range.location, (new as NSString).length - match.range.length))
        }
        guard !shifts.isEmpty else { return edited }
        output += ns.substring(from: last)
        let protected = edited.protected.map { range in
            let delta = shifts.filter { $0.location < range.location }.reduce(0) { $0 + $1.delta }
            return NSRange(location: range.location + delta, length: range.length)
        }
        return Edited(text: output, protected: protected)
    }

    /// Character offsets (as `ReplacementRules` and `StyleRules` count) as UTF-16 ranges.
    private static func utf16Ranges(_ ranges: [Range<Int>], in text: String) -> [NSRange] {
        let count = text.count
        return ranges.compactMap { range in
            guard range.lowerBound >= 0, range.lowerBound <= range.upperBound, range.upperBound <= count else { return nil }
            let start = text.index(text.startIndex, offsetBy: range.lowerBound)
            let end = text.index(start, offsetBy: range.count)
            return NSRange(start..<end, in: text)
        }
    }

    /// Where the Dictionary's words and phrases appear: whole words, any case.
    private static func dictionaryRanges(_ dictionary: [String], in text: String) -> [NSRange] {
        let entries = Set(dictionary.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        let all = NSRange(location: 0, length: (text as NSString).length)
        return entries.flatMap { entry -> [NSRange] in
            let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: entry) + "(?![\\p{L}\\p{N}])"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
            return regex.matches(in: text, range: all).map(\.range)
        }
    }

    private static func isSentenceStart(_ text: NSString, at location: Int) -> Bool {
        let before = text.substring(to: location).trimmingCharacters(in: .whitespaces)
        guard let last = before.last else { return true }
        return ".!?\n".contains(last)
    }

    private static let contraction = try! NSRegularExpression(pattern: "[\\p{L}]+['\u{2019}][\\p{L}]+")
    private static let bareWord = try! NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}'\u{2019}])\\p{L}+(?![\\p{L}\\p{N}'\u{2019}])")
    /// A lower-case "i" on its own or before 'm, 'll, 'd, 've; not "i.e.".
    private static let lowerPronoun = try! NSRegularExpression(
        pattern: "(?<![\\p{L}\\p{N}'\u{2019}.])i(?=(['\u{2019}](m|ll|d|ve)(?![\\p{L}]))|(?![\\p{L}\\p{N}'\u{2019}])(?!\\.\\p{L}))")
    private static let pronoun = try! NSRegularExpression(
        pattern: "(?<![\\p{L}\\p{N}'\u{2019}])I(?=(['\u{2019}](m|ll|d|ve)(?![\\p{L}]))|(?![\\p{L}\\p{N}'\u{2019}]))")
}
