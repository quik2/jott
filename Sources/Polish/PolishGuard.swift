import Foundation

/// The meaning guard: decides whether a projected rewrite is a plausible
/// clean-up of the text the model was given. It reads only that text and the
/// rewrite. When it says no, Jot types the rule-cleaned text instead, exactly
/// as it would with Polish off.
///
/// A port of the study's `guard.py`, plus three checks of Jot's own: an
/// answer or assistant preamble ("Certainly! Here is…") is rejected outright,
/// before the projection could salvage anything from it; every protected
/// text (a replacement's `written`) must come through exactly; and the
/// Dictionary takes the place of the study's fixed glossary.
///
/// Pure and deterministic; the test runner compiles this file.
enum PolishGuard {
    enum Rejection: String, Equatable, CaseIterable {
        case empty
        case answered
        case longer
        case shorter
        case negationAdded = "negation added"
        case negationDropped = "negation dropped"
        case invented
        case contrastDropped = "contrast dropped"
        case dropped
        case number
        case protectedText = "protected text"
    }

    /// Words the guard does not count as dropped content.
    static let softWords: Set<String> = [
        "basically", "literally", "actually", "okay", "ok", "yeah", "right", "gonna", "wanna", "kinda", "sorta",
        "kind", "sort", "um", "uh", "like", "whatever", "stuff", "thing", "things", "guess", "mean", "know",
    ]

    /// Words of the light grammar edits, never "invented".
    static let grammarWords: Set<String> = ["going", "want", "are", "an"]

    static let contrastWords = ["though", "although", "unless", "except", "whereas", "despite", "instead", "neither", "nor"]

    /// How an assistant starts an answer. A dictation that itself starts this
    /// way is left alone (the check compares with the input).
    static let preambles = [
        "certainly", "sure", "of course", "here is", "here's", "here are", "i apologize", "i'm sorry",
        "as an ai", "i can't", "i cannot", "i'd be happy", "absolutely", "great question",
    ]

    /// The raw model output, before the projection: did the model answer
    /// the dictation instead of cleaning it?
    static func answered(input: String, modelOutput: String) -> Bool {
        let output = PolishText.words(modelOutput).prefix(4).joined(separator: " ")
        let start = PolishText.words(input).prefix(4).joined(separator: " ")
        return preambles.contains { output.hasPrefix($0) && !start.hasPrefix($0) }
    }

    /// `input`: what the model was given. `output`: the projected rewrite.
    /// `glossary`: the Dictionary's words and replacement texts.
    /// `protectedTexts`: replacement texts that must come through exactly, in order.
    /// `allowedEmoji`: emoji a messaging profile may add (from the user's own
    /// messages); empty, the default, allows none.
    static func check(
        input: String,
        output: String,
        glossary: [String] = [],
        protectedTexts: [String] = [],
        allowedEmoji: Set<String> = []
    ) -> Rejection? {
        let inputWords = PolishText.words(input), outputWords = PolishText.words(output)
        if outputWords.isEmpty { return .empty }
        let n = Double(inputWords.count)
        if Double(outputWords.count) > 1.3 * n + 4 { return .longer }
        if Double(outputWords.count) < 0.55 * n - 3 { return .shorter }

        let cues = cuePattern.numberOfMatches(in: input, range: NSRange(input.startIndex..., in: input))
        let negationCues = noCuePattern.numberOfMatches(in: input, range: NSRange(input.startIndex..., in: input))
        let inputNegations = PolishText.negationCount(inputWords)
        let outputNegations = PolishText.negationCount(outputWords)
        if outputNegations > inputNegations { return .negationAdded }
        if outputNegations < inputNegations - negationCues { return .negationDropped }

        let glossaryWords = Set(glossary.flatMap(PolishText.words)).union(grammarWords)
        let pool = PolishText.joinedPool(inputWords).union(glossaryWords)
        let outputContent = PolishText.content(outputWords)
        let invented = outputContent.filter { !isFuzzyMember($0, of: pool) && !PolishText.isDigits($0) }
        if Double(invented.count) > max(2, 0.1 * Double(outputContent.count)) { return .invented }
        // An emoji the speaker did not say is invented content too.
        let inputEmoji = Set(emoji(in: input))
        let allowed = Set(allowedEmoji.flatMap { emoji(in: $0) })
        if emoji(in: output).contains(where: { !inputEmoji.contains($0) && !allowed.contains($0) }) { return .invented }

        for word in contrastWords where cues == 0 {
            if inputWords.filter({ $0 == word }).count > outputWords.filter({ $0 == word }).count {
                return .contrastDropped
            }
        }

        let outputPool = PolishText.joinedPool(outputWords)
        let inputContent = PolishText.content(inputWords)
        // A word the recogniser split ("photo synthesis", "Pavlov ian") and
        // the rewrite joined is kept, not dropped: both halves count.
        let outputSet = Set(outputWords)
        var joined: Set<String> = []
        for (a, b) in zip(inputWords, inputWords.dropFirst()) where isFuzzyMember(a + b, of: outputSet) {
            joined.insert(a); joined.insert(b)
        }
        var missing = inputContent.filter {
            !softWords.contains($0) && !joined.contains($0) && !isFuzzyMember($0, of: outputPool)
                && !PolishText.numberWords.contains($0)
        }
        // A content word said twice far apart but kept once is dropped content too.
        var outputCounts: [String: Int] = [:]
        for word in outputWords { outputCounts[word, default: 0] += 1 }
        var inputCounts: [String: Int] = [:]
        for word in inputContent where !softWords.contains(word) { inputCounts[word, default: 0] += 1 }
        for (word, count) in inputCounts {
            let kept = outputCounts[word] ?? 0
            guard count > 1, kept > 0, kept < count else { continue }
            let positions = inputWords.indices.filter { inputWords[$0] == word }
            let closest = zip(positions, positions.dropFirst()).map { $1 - $0 }.min() ?? 0
            if closest > 6 { missing += Array(repeating: word, count: count - kept) }
        }
        let limit = max(2, (cues > 0 ? 0.35 : 0.12) * Double(inputContent.count))
        if Double(missing.count) > limit { return .dropped }

        let inputDigits = Set(PolishText.digitRuns(input))
        let outputDigits = PolishText.digitRuns(output)
        let spokeNumbers = inputWords.contains { PolishText.numberWords.contains($0) }
        if !outputDigits.isEmpty, !spokeNumbers, outputDigits.contains(where: { !inputDigits.contains($0) }) {
            // List numbering ("1. ", "2) ") is allowed.
            for digits in outputDigits where !inputDigits.contains(digits) && !isListNumber(digits, in: output) {
                return .number
            }
        }

        if !containsInOrder(protectedTexts, in: output) { return .protectedText }
        return nil
    }

    /// Every text occurs in `output`, exactly and without overlapping, in this order.
    static func containsInOrder(_ texts: [String], in output: String) -> Bool {
        var searchStart = output.startIndex
        for text in texts where !text.isEmpty {
            guard let found = output.range(of: text, range: searchStart..<output.endIndex) else { return false }
            searchStart = found.upperBound
        }
        return true
    }

    /// Pictographs (emoji), as scalars.
    static func emoji(in text: String) -> [Unicode.Scalar] {
        text.unicodeScalars.filter { $0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value >= 0x2190 && !("0"..."9").contains($0)) }
    }

    // MARK: - Private

    private static let cuePattern = try! NSRegularExpression(
        pattern: "\\b(sorry|no wait|wait no|i mean|or rather|scratch that|actually no|no no|let me rephrase|i meant)\\b",
        options: [.caseInsensitive])

    private static let noCuePattern = try! NSRegularExpression(
        pattern: "\\bno\\b(?=[ ,]+(wait|sorry|no|i mean|actually))",
        options: [.caseInsensitive])

    /// guard.py's `_fuzzy`: the word, its plural or singular, or a word of
    /// similar length spelled at least 80% alike.
    static func isFuzzyMember(_ word: String, of pool: Set<String>) -> Bool {
        if pool.contains(word) { return true }
        var singular = word
        while singular.hasSuffix("s") { singular.removeLast() }
        if pool.contains(singular) || pool.contains(word + "s") { return true }
        let length = word.unicodeScalars.count
        return pool.contains { candidate in
            abs(candidate.unicodeScalars.count - length) <= 3 && SequenceMatcher.ratio(word, candidate) >= 0.8
        }
    }

    private static func isListNumber(_ digits: String, in output: String) -> Bool {
        let pattern = "(^|\\n)\\s*" + NSRegularExpression.escapedPattern(for: digits) + "[.)]\\s"
        return output.range(of: pattern, options: .regularExpression) != nil
    }
}
