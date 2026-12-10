import Foundation

/// The guard: refuses a reply only when it is broken, never because it
/// rewrote too much. When it says no, Jott types the rule-cleaned text
/// instead, exactly as it would with Polish off.
///
/// Broken means: nothing came back; the model answered or acted on the
/// dictation instead of writing it down; the reply ran away in length (far
/// longer, or a small part of it); or a Dictionary replacement's text did not
/// come through exactly. Each bound was set from a commercial dictation
/// app's own rewrites of one speaker's dictations (about 5,000), so that none
/// of those would be refused (docs/DESIGN.md, "The guard").
///
/// Pure and deterministic; the test runner compiles this file.
enum PolishGuard {
    enum Rejection: String, Equatable, CaseIterable {
        case empty
        case answered
        case longer
        case shorter
        case protectedText = "protected text"
    }

    /// At most this many words per input word, plus `lengthSlack`. The
    /// reference rewrites reached 1.57 times their input.
    static let maxLengthRatio = 1.6
    /// At least this many words per input word, minus `lengthSlack`. The
    /// reference rewrites went down to 0.33 of their input (a ramble that
    /// was mostly fillers).
    static let minLengthRatio = 0.3
    static let lengthSlack = 4.0

    /// A reply with at least this many content words of its own, fewer than
    /// `minOwnShare` of them said by the speaker, is about something else:
    /// an answer, not a rewrite. In the reference rewrites at least 38% of
    /// the content words came from the speaker.
    static let minContentWords = 6
    static let minOwnShare = 0.3

    /// How an assistant starts an answer. A dictation that itself starts
    /// any of these ways is left alone (the check compares with the input).
    static let preambles = [
        "certainly", "sure", "of course", "here is", "here's", "here are", "i apologize", "i'm sorry",
        "as an ai", "i can't", "i cannot", "i'd be happy", "absolutely", "great question",
    ]

    /// `input`: what the model was given. `output`: its cleaned reply.
    /// `protectedTexts`: replacement texts that must come through exactly, in order.
    static func check(input: String, output: String, protectedTexts: [String] = []) -> Rejection? {
        let inputWords = PolishText.words(input), outputWords = PolishText.words(output)
        if outputWords.isEmpty { return .empty }
        if answered(input: input, modelOutput: output) { return .answered }
        let n = Double(inputWords.count)
        if Double(outputWords.count) > maxLengthRatio * n + lengthSlack { return .longer }
        if Double(outputWords.count) < minLengthRatio * n - lengthSlack { return .shorter }
        if !containsInOrder(protectedTexts, in: output) { return .protectedText }
        return nil
    }

    /// Did the model answer the dictation instead of writing it down? It
    /// opens like an assistant (and the dictation did not), or most of what
    /// it says was never said.
    static func answered(input: String, modelOutput: String) -> Bool {
        let inputWords = PolishText.words(input), outputWords = PolishText.words(modelOutput)
        let output = outputWords.prefix(4).joined(separator: " ")
        let start = inputWords.prefix(4).joined(separator: " ")
        // "Here's the plan" may well come back as "Here are the plans".
        if preambles.contains(where: { output.hasPrefix($0) }), !preambles.contains(where: { start.hasPrefix($0) }) {
            return true
        }
        let content = PolishText.content(outputWords)
        guard content.count >= minContentWords else { return false }
        let said = PolishText.joinedPool(inputWords)
        let own = content.filter { isFuzzyMember($0, of: said) }.count
        return Double(own) < minOwnShare * Double(content.count)
    }

    // MARK: - A message written for the user

    /// Why a message the user asked for ("respond", "tell her…") is not typed.
    enum MessageRejection: String, Equatable, CaseIterable {
        case empty
        /// It talks to the user or about the writing ("Here's a reply:",
        /// "As an AI", "I'll tell her"), or repeats the request.
        case notTheMessage = "not the message"
        /// Several versions to choose from.
        case options
        /// The whole message in quotation marks.
        case quoted
        /// Far longer than any message asked for this way.
        case longer
    }

    /// At most this many words: a long email is about this long.
    static let maxMessageWords = 160

    /// Assistant talk, anywhere in a message (lower-cased).
    static let messageChatter = [
        "\\bas an ai\\b", "\\blanguage model\\b", "\\bi'?m an ai\\b",
        "\\bi (?:can't|cannot|can not|am unable to|'m unable to|won't be able to) (?:help|assist|write|do that)\\b",
        "\\b(?:you could|you can|you might|you may want to) (?:say|reply|respond|write|text|send)\\b",
        "\\b(?:option|alternative) (?:1|2|3|one|two|three)\\b",
        "\\bhere(?:'s| is| are) (?:a |an |the |your |my |some |one |two |three )?(?:possible |quick |short |simple |casual |draft |suggested |friendly )*(?:reply|replies|response|responses|message|messages|text|draft|drafts|options?)\\b",
        "\\b(?:your|suggested|a possible) (?:reply|response|message)(?: to (?:him|her|them))?\\s*:",
    ]

    /// How a message must not start: a label, talk to the user about it
    /// ("Sure, here's…"), or the request written back ("Tell him I'm down").
    static let messageOpenings = [
        "^(?:reply|response|message|draft|text|answer|subject)\\s*:",
        "^(?:sure|certainly|of course|okay|ok|absolutely|got it)[,!.]*\\s+(?:here(?:'s| is| are)|i'?ll|i will|i can)\\b",
        "^(?:tell|ask|let) (?:him|her|them) (?:that |know )?",
        "^(?:respond|reply|answer)\\b",
    ]

    /// `request`: what the user said (the model's input). `message`: the
    /// message after the marker, cleaned. Nil when it may be typed.
    static func checkMessage(request: String, message: String) -> MessageRejection? {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return .empty }  // an emoji alone is a message
        let words = PolishText.words(message)
        if words.count > maxMessageWords { return .longer }
        let lower = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        if messageOpenings.contains(where: { lower.range(of: $0, options: .regularExpression) != nil })
            || messageChatter.contains(where: { lower.range(of: $0, options: .regularExpression) != nil }) {
            return .notTheMessage
        }
        if let first = text.first, let last = text.last, text.count > 1,
           "\"\u{201C}\u{201D}'\u{2018}".contains(first), "\"\u{201C}\u{201D}'\u{2019}".contains(last),
           text.dropFirst().dropLast().allSatisfy({ !"\"\u{201C}\u{201D}".contains($0) }) {
            return .quoted
        }
        // Alternatives: a line that is only "or", or two or more quoted lines.
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let quotedLines = lines.filter { line in
            let bare = line.replacingOccurrences(of: "^(?:[-*•]|\\d+[.)])\\s*", with: "", options: .regularExpression)
            return bare.first.map { "\"\u{201C}".contains($0) } ?? false
        }
        if lines.contains(where: { $0.lowercased() == "or" }) || quotedLines.count >= 2 { return .options }
        // The request written back ("Respond", "Reply to her") is not a message.
        if PolishText.words(request) == words { return .notTheMessage }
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

    /// The word, its plural or singular, or a word of similar length spelled
    /// at least 80% alike (a mis-heard word put right still counts as said).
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
}
