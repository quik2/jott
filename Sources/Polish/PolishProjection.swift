import Foundation

/// The edit projection: keeps a rewrite's punctuation, capitals, line breaks
/// and its deletions of fillers, repeats and retracted words, plus a short
/// list of normalisations ("gonna" → "going to", spoken numbers → digits, a
/// split word joined, a mis-heard word with a close spelling), and undoes
/// every other change of words. What comes out is the input with edits only;
/// the model cannot reword, add content or drop content through it.
///
/// A port of the study's `project.py` in its strict mode (non-filler
/// deletions are undone too), with two additions for the Dictionary:
///
/// - **No over-correction into a Dictionary term.** A word may become a
///   Dictionary term only when it sounds or is spelled like it ("cloud" →
///   "Claude", "git hub" → "GitHub"), never because the term is in the list
///   ("what not" → "Notion" and "open claw" → "OpenAI" were the study's
///   failures). See `isCloseMatch`.
/// - **Dictionary words survive.** A Dictionary word in the input is never
///   replaced by another word, and keeps its exact capitals.
///
/// Pure and deterministic; the test runner compiles this file.
enum PolishProjection {
    /// What may be deleted without a self-correction cue nearby.
    static let deletable: Set<String> = [
        "um", "uh", "uhm", "umm", "er", "erm", "like", "so", "and", "but", "okay", "ok", "basically", "right",
        "yeah", "then", "just", "kind", "of", "i", "mean", "you", "know", "well", "because", "oh", "sort",
        "literally",
    ]

    /// Words a rewrite may insert ("going to", "an", "there are"...).
    static let allowedInsertions: Set<String> = [
        "going", "to", "want", "are", "an", "a", "that", "the", "is", "of", "and", "have", "got", "i", "it",
        "this", "there", "be",
    ]

    /// Fixed expansions.
    static let expansions: [[String]: [String]] = [
        ["gonna"]: ["going", "to"], ["wanna"]: ["want", "to"], ["gotta"]: ["got", "to"],
        ["there's"]: ["there", "are"], ["kinda"]: ["kind", "of"],
    ]

    private static let agreementForms: Set<String> = ["is", "are", "was", "were", "has", "have", "do", "does"]
    private static let trailingClausePunctuation: Set<Character> = [".", ",", ";", ":", "?", "!"]
    private static let trailingMarks: Set<Character> = [".", ",", ";", ":", "?", "!", "\""]

    /// How much may change besides punctuation, capitals and deletions
    /// (`PolishProfile.EditLevel`).
    enum Level: Equatable {
        /// No word added, and a word changed only when its letters stay the
        /// same ("e mail" -> "e-mail") or it was mis-heard ("two-vactor" ->
        /// "two-factor", see `lightFix`). Never a word that looks like code.
        case light
        /// The study's projection: the normalisations below as well.
        case full
    }

    /// `input`: the text the model was given. `output`: what it wrote.
    /// `glossary`: the Dictionary's words, as typed.
    static func project(input: String, output: String, glossary: [String] = [], level: Level = .full) -> String {
        let inputTokens = PolishText.whitespaceTokens(input)
        let (outputTokens, separators) = splitKeepingWhitespace(output)
        let inputNorm = inputTokens.map(norm)
        let outputNorm = outputTokens.map(norm)
        let terms = GlossaryTerms(glossary)

        var result: [(separator: String, token: String)] = []
        func emitOutput(_ range: Range<Int>) {
            for k in range { result.append((separators[k], outputTokens[k])) }
        }

        for op in SequenceMatcher(inputNorm, outputNorm).opcodes() {
            switch op.tag {
            case .equal:
                for (offset, k) in op.b.enumerated() {
                    // A Dictionary word keeps its capitals as the user wrote it.
                    let source = inputTokens[op.a.lowerBound + offset]
                    let token = terms.keepsCasing(source) ? recased(outputTokens[k], like: source) : outputTokens[k]
                    result.append((separators[k], token))
                }
            case .delete:
                let deleted = Array(inputNorm[op.a])
                let windowStart = max(0, op.a.lowerBound - 2)
                let windowEnd = min(inputNorm.count, op.a.upperBound + 6)
                let nearCue = containsCue(inputNorm[windowStart..<windowEnd].joined(separator: " "))
                let neighbours = Array(inputNorm[max(0, op.a.lowerBound - 6)..<op.a.lowerBound])
                    + Array(inputNorm[op.a.upperBound..<min(inputNorm.count, op.a.upperBound + 6)])
                let repeated = deleted.allSatisfy { neighbours.contains($0) }
                let protectedTerm = deleted.contains { terms.contains($0) }
                if protectedTerm || !(deleted.allSatisfy { deletable.contains($0) } || nearCue || repeated) {
                    // Put the words back; a sentence break before them would split them off.
                    if let last = result.popLast() {
                        result.append((last.separator, stripTrailing(last.token, trailingClausePunctuation)))
                    }
                    for token in inputTokens[op.a] { result.append((" ", stripTrailing(token, trailingClausePunctuation))) }
                }
            case .insert:
                let inserted = outputNorm[op.b]
                if inserted.allSatisfy({ $0.isEmpty || (level == .full && (allowedInsertions.contains($0) || isAllDigits($0))) }) {
                    emitOutput(op.b)
                } else {
                    // Drop the words but keep the punctuation they ended with.
                    let tail = trailingRun(outputTokens[op.b.upperBound - 1], trailingMarks)
                    if !tail.isEmpty, let last = result.popLast() {
                        result.append((last.separator, stripTrailing(last.token, trailingClausePunctuation) + tail))
                    }
                }
            case .replace:
                let from = Array(inputNorm[op.a]), to = Array(outputNorm[op.b])
                let allowed = level == .full
                    ? allowedReplacement(from, to, terms: terms)
                    : from.joined() == to.joined()
                        || lightFix(from, to, raw: Array(inputTokens[op.a]), terms: terms)
                if allowed {
                    emitOutput(op.b)
                } else {
                    let lead = outputTokens[op.b.lowerBound]
                    let tail = trailingRun(outputTokens[op.b.upperBound - 1], trailingMarks)
                    var tokens = inputTokens[op.a].map { stripTrailing($0, trailingClausePunctuation) }
                    // A capital the rewrite gave a sentence start carries over;
                    // a capital that belonged to the rejected word ("ChatGPT") does not.
                    let separator = separators[op.b.lowerBound]
                    let sentenceStart = result.last.map { last in
                        separator.contains(where: \.isNewline) || last.token.last.map { ".?!".contains($0) } == true
                    } ?? true
                    if let first = lead.first, first.isUppercase, sentenceStart, !tokens.isEmpty {
                        tokens[0] = tokens[0].prefix(1).uppercased() + tokens[0].dropFirst()
                    }
                    if !tokens.isEmpty { tokens[tokens.count - 1] += tail }
                    for (i, token) in tokens.enumerated() {
                        result.append((i == 0 ? separators[op.b.lowerBound] : " ", token))
                    }
                }
            }
        }
        // Only the rewrite's first word has no space before it; when words of
        // the input were put back in front of it, it needs one (project.py
        // ran them together: "no no noBut").
        return result.enumerated().map { index, entry in
            (index > 0 && entry.separator.isEmpty ? " " : entry.separator) + entry.token
        }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether replacing the words `from` (input) with `to` (rewrite) is one
    /// of the allowed normalisations. Both are `norm`ed tokens.
    static func allowedReplacement(_ from: [String], _ to: [String], terms: GlossaryTerms = GlossaryTerms([])) -> Bool {
        if from.joined() == to.joined() { return true }  // "back end" -> "backend", a split or join
        // The Dictionary first: nothing turns into a term unless it sounds or
        // is spelled like it, and no term turns into anything else.
        // A term may be joined to a neighbour ("AI generated" -> "AI-generated"), never lost.
        let keeps = { (term: String) in to.contains { $0.hasPrefix(term) || $0.hasSuffix(term) } }
        if from.contains(where: { terms.contains($0) && !keeps($0) }) { return false }
        let newTerms = to.filter { terms.contains($0) && !from.contains($0) }
        if !newTerms.isEmpty {
            return from.count <= 3 && to.count <= 3 && isCloseMatch(from.joined(), to.joined())
        }
        if let expanded = expansions[from], expanded == to { return true }
        if (to + from).allSatisfy({ isNumberLike($0) || PolishText.numberWords.contains($0) }) { return true }
        if to.contains(where: { PolishText.isDigits($0) }),
           from.contains(where: { PolishText.numberWords.contains($0) || ["percent", "dollars", "point"].contains($0) }) {
            return true
        }
        if from.count <= 3, to.count <= 3,
           SequenceMatcher.ratio(from.joined(separator: " "), to.joined(separator: " ")) >= 0.6 {
            return true  // a spelling or mis-hearing fix; the model judges it from the context
        }
        if Set([from, to]).isSubset(of: [["a"], ["an"]]) { return true }
        if from.count == 1, to.count == 1, stripS(from[0]) == stripS(to[0]) { return true }  // agreement
        if from.count == 1, to.count == 1, Set([from[0], to[0]]).isSubset(of: agreementForms) { return true }
        return false
    }

    /// The one word change the light level allows besides a split or join:
    /// a mis-heard word put right ("two-vactor" -> "two-factor", "posgres"
    /// -> "Postgres"), by the same rule as the full level (the model judges
    /// the right word from the context), but never a token that looks like
    /// code (`raw` is the input as typed: snake_case, camelCase, paths,
    /// digits), so a command or an identifier comes through exactly.
    static func lightFix(_ from: [String], _ to: [String], raw: [String], terms: GlossaryTerms) -> Bool {
        guard !raw.contains(where: looksLikeCode) else { return false }
        // Word for word, content words only: "gonna" -> "going to" and a/an
        // are the full level's grammar edits, not mis-hearings.
        guard from.count <= 3, from.count == to.count, from.allSatisfy({ $0.count >= 3 }),
              SequenceMatcher.ratio(from.joined(separator: " "), to.joined(separator: " ")) >= 0.6 else { return false }
        return allowedReplacement(from, to, terms: terms)
    }

    static func looksLikeCode(_ token: String) -> Bool {
        let word = stripTrailing(token, trailingMarks)
        if word.contains(where: { "_/\\.:=(){}[]<>$`@#~|*".contains($0) || $0.isNumber }) { return true }
        // camelCase or an inner capital ("useState", "iOS", "GitHub").
        return zip(word, word.dropFirst()).contains { $0.isLowercase && $1.isUppercase }
    }

    /// A word may become a Dictionary term only when it is spelled like it
    /// (character similarity 0.8 or more) or sounds like it (the same
    /// consonant skeleton, `soundKey`). Letters only, lower case.
    static func isCloseMatch(_ heard: String, _ term: String) -> Bool {
        let a = heard.filter(\.isLetter), b = term.filter(\.isLetter)
        guard !a.isEmpty, !b.isEmpty else { return a == b }
        if SequenceMatcher.ratio(a, b) >= 0.8 { return true }
        return soundKey(a) == soundKey(b)
    }

    /// A Soundex-like key over the whole word (not cut to four places): each
    /// consonant becomes its sound class, repeats collapse, vowels separate
    /// classes and are dropped, "h" is ignored. Unlike Soundex, "w" is a
    /// class of its own, so "berry rush" does not sound like "BerryWish".
    /// A leading vowel counts as "0", so "openai" and "openclaw" differ.
    static func soundKey(_ word: String) -> String {
        var key = ""
        var previous: Character?
        var started = false
        for letter in word.lowercased() {
            let code: Character?
            switch letter {
            case "b", "f", "p", "v": code = "1"
            case "c", "g", "j", "k", "q", "s", "x", "z": code = "2"
            case "d", "t": code = "3"
            case "l": code = "4"
            case "m", "n": code = "5"
            case "r": code = "6"
            case "w": code = "7"
            case "h": continue
            case "a", "e", "i", "o", "u", "y":
                if !started { key.append("0"); started = true }
                previous = nil
                continue
            default: continue
            }
            started = true
            if let code, code != previous { key.append(code) }
            previous = code
        }
        return key
    }

    /// The Dictionary's words, as the projection checks them.
    struct GlossaryTerms {
        /// `norm`ed words of every term.
        private let words: Set<String>
        /// Terms as written, for their capitals.
        private let cased: Set<String>

        init(_ glossary: [String]) {
            var words: Set<String> = []
            var cased: Set<String> = []
            for term in glossary {
                for token in PolishText.whitespaceTokens(term) {
                    let normed = PolishProjection.norm(token)
                    guard !normed.isEmpty else { continue }
                    words.insert(normed)
                    cased.insert(String(token.filter { $0.isLetter || $0.isNumber }))
                }
            }
            self.words = words
            self.cased = cased
        }

        func contains(_ normed: String) -> Bool { words.contains(normed) }

        /// The input token spells a term with its exact capitals.
        func keepsCasing(_ token: String) -> Bool {
            let letters = String(token.filter { $0.isLetter || $0.isNumber })
            return !letters.isEmpty && cased.contains(letters)
        }
    }

    // MARK: - Helpers (each mirrors one line of project.py)

    /// Lower case, curly apostrophe made straight, then only a-z, 0-9 and '.
    static func norm(_ token: String) -> String {
        String(token.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").unicodeScalars.filter {
            ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "'"
        }.map(Character.init))
    }

    /// `re.split(r'(\s+)', text)`: tokens, and the whitespace before each.
    static func splitKeepingWhitespace(_ text: String) -> (tokens: [String], separators: [String]) {
        var tokens: [String] = [], separators: [String] = []
        var buffer = "", current = ""
        for character in text {
            if character.isWhitespace || character.isNewline {
                if !current.isEmpty { tokens.append(current); current = "" }
                buffer.append(character)
            } else {
                if current.isEmpty { separators.append(buffer); buffer = "" }
                current.append(character)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return (tokens, separators)
    }

    /// project.py's `CUE`, searched in the normalised words around a deletion.
    private static let cuePattern = try! NSRegularExpression(
        pattern: "\\b(sorry|wait|i mean|or rather|scratch that|actually|i meant)\\b")

    private static func containsCue(_ text: String) -> Bool {
        cuePattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func isNumberLike(_ token: String) -> Bool {
        !token.isEmpty && token.allSatisfy { $0.isASCII && ($0.isNumber || ".,:%$".contains($0)) }
    }

    private static func isAllDigits(_ token: String) -> Bool {
        !token.isEmpty && token.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private static func stripS(_ word: String) -> Substring {
        var end = word.endIndex
        while end > word.startIndex, word[word.index(before: end)] == "s" { end = word.index(before: end) }
        return word[..<end]
    }

    static func stripTrailing(_ token: String, _ marks: Set<Character>) -> String {
        var token = token
        while let last = token.last, marks.contains(last) { token.removeLast() }
        return token
    }

    static func trailingRun(_ token: String, _ marks: Set<Character>) -> String {
        String(token.reversed().prefix(while: { marks.contains($0) }).reversed())
    }

    /// `token` with the letters of `like` where they spell the same word.
    private static func recased(_ token: String, like source: String) -> String {
        let sourceLetters = Array(source.filter { $0.isLetter || $0.isNumber })
        var index = 0
        var out = ""
        for character in token {
            if (character.isLetter || character.isNumber), index < sourceLetters.count,
               character.lowercased() == sourceLetters[index].lowercased() {
                out.append(sourceLetters[index])
                index += 1
            } else {
                out.append(character)
            }
        }
        return out
    }
}
