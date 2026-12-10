import Foundation

// "Your texting style" (docs/DESIGN.md): what Jott learns, once and on this
// Mac, from the messages the user sent in Messages, and the hint it gives
// Polish when a dictation goes into a messaging app.
//
// Pure: the test runner compiles this file. Nothing here reads a database,
// logs or keeps a message's text beyond the few examples in the profile.

/// One message the user sent, as read from Messages: its text, when, and
/// which conversation it was in (an opaque number from Messages' own
/// database, never a name, number or address). Exists only while learning.
struct SentMessage: Equatable, Sendable {
    let text: String
    let date: Date
    let conversation: Int64?
}

/// A word or emoji and how often it was used.
struct PersonalStyleCount: Codable, Equatable, Sendable {
    var value: String
    /// Occurrences.
    var count: Int
    /// Share of the messages analysed that contain it, 0...1.
    var share: Double
}

/// A texting abbreviation from the curated list and how the user uses it.
struct PersonalStyleAbbreviation: Codable, Equatable, Sendable {
    var abbreviation: String
    var count: Int
    /// The words it stands for, when it stands for exactly one phrase
    /// ("rn" for "right now"); nil for "lol" and the like.
    var expansion: String?
    /// How often the user writes the abbreviation where they could have
    /// written the expansion: count / (count + times the expansion was
    /// written). nil without an expansion.
    var rate: Double?
}

/// The numbers Jott learns from the sent messages. Every share is 0...1.
struct PersonalStyleFingerprint: Codable, Equatable, Sendable {
    /// How many messages were analysed (after filtering).
    var messageCount: Int
    /// Of the messages that start with a letter (not "I"), how many start lower case.
    var lowercaseStart: Double
    /// How messages end: a full stop, "?", "!", an emoji, a letter or digit
    /// (nothing), or anything else (an ellipsis, a bracket).
    var endsWithFullStop: Double
    var endsWithQuestion: Double
    var endsWithExclamation: Double
    var endsWithEmoji: Double
    var endsBare: Double
    /// Of the messages that end with a full stop or with nothing, how many
    /// end with a full stop: whether statements get one.
    var fullStopOnStatements: Double
    /// Of the pronoun "I" ("I", "I'm", "I'll", ...), how many are written lower case.
    var lowercaseI: Double
    var pronounCount: Int
    /// Of contractions ("don't" or "dont"), how many are written without the apostrophe.
    var apostropheFree: Double
    var contractionCount: Int
    /// Messages with at least one emoji, and emoji per message.
    var emojiMessages: Double
    var emojiPerMessage: Double
    /// The most used emoji, most first (at most `PersonalStyleFingerprinting.topEmojiCount`).
    var topEmojis: [PersonalStyleCount]
    /// Abbreviations from the curated list the user writes, most first.
    var abbreviations: [PersonalStyleAbbreviation]
    /// Other words the user writes often that are in no dictionary ("haha",
    /// "yesss"). Names are excluded as far as Jott can tell.
    var frequentWords: [PersonalStyleCount]
    /// Words per message.
    var medianWords: Double
    var p25Words: Double
    var p75Words: Double
    var p90Words: Double
    /// Of the messages, how many followed the user's previous message in the
    /// same conversation within 60 seconds: one thought sent in pieces.
    var splitShare: Double
    /// Commas per message, and messages with at least one comma.
    var commasPerMessage: Double
    var commaMessages: Double
}

/// One kept message, for Polish to see how the user writes. `vector` is its
/// sentence embedding when one was available at learn time.
struct PersonalStyleExample: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var text: String
    var vector: [Float]?

    enum CodingKeys: String, CodingKey { case id, text, vector }

    init(id: String, text: String, vector: [Float]? = nil) {
        self.id = id
        self.text = text
        self.vector = vector
    }

    // The vector is stored as base64 of little-endian Float32s: a tenth of
    // the size of a JSON number list, and exact.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        text = try c.decode(String.self, forKey: .text)
        if let encoded = try c.decodeIfPresent(String.self, forKey: .vector), let data = Data(base64Encoded: encoded),
           data.count % 4 == 0 {
            vector = stride(from: 0, to: data.count, by: 4).map { offset in
                let bits = UInt32(data[offset]) | UInt32(data[offset + 1]) << 8
                    | UInt32(data[offset + 2]) << 16 | UInt32(data[offset + 3]) << 24
                return Float(bitPattern: bits)
            }
        } else {
            vector = nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(text, forKey: .text)
        if let vector {
            var data = Data(capacity: vector.count * 4)
            for value in vector {
                let bits = value.bitPattern
                data.append(contentsOf: [UInt8(bits & 0xFF), UInt8(bits >> 8 & 0xFF),
                                         UInt8(bits >> 16 & 0xFF), UInt8(bits >> 24 & 0xFF)])
            }
            try c.encode(data.base64EncodedString(), forKey: .vector)
        }
    }
}

/// Everything Jott keeps: the numbers, the sentence for Polish, the examples
/// and when they were learned. Never the database or the other messages.
struct PersonalStyleProfile: Codable, Equatable, Sendable {
    var learnedAt: Date
    /// Messages analysed (after filtering).
    var analysedCount: Int
    var fingerprint: PersonalStyleFingerprint
    /// The plain-English summary given to Polish and shown on the Style page.
    var description: String
    /// Which embedding made the examples' vectors (`SentenceEmbedder.identifier`); nil when none did.
    var embedding: String?
    var examples: [PersonalStyleExample]
}

/// What Polish gets for one dictation into a messaging app.
struct PersonalStyleHint: Equatable, Sendable {
    /// One line for the prompt on how the user texts, with none of their
    /// words and nothing about length (`PersonalStyleHints.register`).
    var register: String
    /// Four of the user's own messages, only when the user may be asking for
    /// a message to be written: two most like this dictation in meaning,
    /// then two most like it in form (`PersonalStyleRetrieval.forDictation`).
    var examples: [String]

    // Deterministic switches, carried out by fixed code, not asked of the
    // model. Each is a habit the fingerprint measured with confidence: true
    // when the user nearly always does it, false when they nearly never do
    // (then the opposite is applied), nil when the measurement cannot settle
    // it. A settled switch wins over the Writing page's Style for that one
    // habit; nil leaves it to the Style (`StyleStep`).

    /// Lower-case sentence starts; false: a capital at every sentence start.
    var lowercaseStart: Bool?
    /// No full stop at the very end; false: a full stop after a bare last word.
    var dropFinalPeriod: Bool?
    /// No commas (except between digits); false: commas as written, even after an opener.
    var dropCommas: Bool?
    /// The pronoun "I" lower case ("i'm"); false: always "I".
    var lowercaseI: Bool?
    /// Contractions without the apostrophe ("dont"); false: always with it ("don't").
    var dropApostrophes: Bool?
    /// Phrases the user nearly always abbreviates ("right now" → "rn"):
    /// used only in a message Polish writes for them, never on words they
    /// said (`StyleStep`).
    var abbreviations: [PersonalStyleAbbreviation]
}

/// The hook for the pipeline: a hint for a dictation, or nil (not a
/// messaging app, or no style learned). An empty `dictation` asks for the
/// switches only (Polish is off, so no examples are needed). Implementations
/// must be safe to call from any thread.
protocol PersonalStyleProviding: AnyObject, Sendable {
    func styleHint(for kind: AppKind, dictation: String) -> PersonalStyleHint?
}

/// From a stored profile to a hint. Pure: the embedder is passed in.
enum PersonalStyleHints {
    /// The kinds of app the texting style applies to: personal messages
    /// (Messages, WhatsApp, Telegram, Signal and the rest of that list in
    /// `AppKindTable`). Work chat and email keep their own profiles.
    static let messagingKinds: Set<AppKind> = [.personal]

    /// How many examples go with a hint (Polish shows at most five).
    static let exampleCount = 4

    // Thresholds for the switches. A habit is settled only when the user
    // does it nearly always (at least `settledAt`) or nearly never (at most
    // `settledNeverAt`), over at least `minimumUses` chances, so Jott never
    // imposes a habit they only sometimes have, and the Writing page's Style
    // decides the rest.
    static let settledAt = 0.9
    static let settledNeverAt = 0.1
    static let minimumUses = 20             // pronouns, contractions, statements or messages seen
    /// Commas are rarer than the other habits even for people who use them
    /// (most short texts have no place for one), so "no commas" needs a
    /// lower share, and messages long enough to have had a place for one.
    static let dropCommasBelow = 0.04
    static let commasMinimumMedianWords = 3.0
    static let emojiMessagesAtLeast = 0.02  // fewer emoji than this: none are usual
    static let emojiMinimumCount = 3
    static let abbreviationRateAt = 0.6
    static let abbreviationMinimumCount = 5

    /// true at `settledAt` or more, false at `settledNeverAt` or less, nil in
    /// between or with fewer than `minimumUses` chances.
    static func settled(_ share: Double, uses: Int) -> Bool? {
        guard uses >= minimumUses else { return nil }
        if share >= settledAt { return true }
        if share <= settledNeverAt { return false }
        return nil
    }

    /// The switches the fingerprint settles (`PersonalStyleHint`).
    static func switches(_ f: PersonalStyleFingerprint) -> (lowercaseStart: Bool?, dropFinalPeriod: Bool?, dropCommas: Bool?,
                                                            lowercaseI: Bool?, dropApostrophes: Bool?) {
        let statements = Int(((f.endsWithFullStop + f.endsBare) * Double(f.messageCount)).rounded())
        var dropCommas: Bool?
        if f.messageCount >= minimumUses {
            if f.commaMessages < dropCommasBelow, f.medianWords >= commasMinimumMedianWords { dropCommas = true }
            else if f.commaMessages >= settledAt { dropCommas = false }
        }
        let fullStops = settled(f.fullStopOnStatements, uses: statements)
        return (lowercaseStart: settled(f.lowercaseStart, uses: f.messageCount),
                dropFinalPeriod: fullStops.map { !$0 },
                dropCommas: dropCommas,
                lowercaseI: settled(f.lowercaseI, uses: f.pronounCount),
                dropApostrophes: settled(f.apostropheFree, uses: f.contractionCount))
    }

    static func hint(for kind: AppKind, dictation: String, profile: PersonalStyleProfile?,
                     embedder: (any SentenceEmbedder)? = nil) -> PersonalStyleHint? {
        guard messagingKinds.contains(kind), let profile else { return nil }
        let f = profile.fingerprint
        let switches = switches(f)
        // No dictation, no examples: only the switches were asked for.
        let examples = dictation.isEmpty ? [] : PersonalStyleRetrieval.forDictation(
            dictation, in: profile.examples, count: exampleCount, embedder: embedder, embedding: profile.embedding,
            dropsCommas: switches.dropCommas == true)
        return PersonalStyleHint(
            register: register(f),
            examples: examples.map(\.text),
            lowercaseStart: switches.lowercaseStart,
            dropFinalPeriod: switches.dropFinalPeriod,
            dropCommas: switches.dropCommas,
            lowercaseI: switches.lowercaseI,
            dropApostrophes: switches.dropApostrophes,
            abbreviations: f.abbreviations.filter {
                $0.expansion != nil && $0.count >= abbreviationMinimumCount && ($0.rate ?? 0) >= abbreviationRateAt
            })
    }

    /// The register line Polish reads for a texter: how casual they are,
    /// from measured habits only. Never their words (the model performed a
    /// list of the user's slang on words they had said) and never a length
    /// (a dictation keeps every point). Their capitals and punctuation are
    /// applied by code, not asked of the model.
    static func register(_ f: PersonalStyleFingerprint) -> String {
        let casual = f.fullStopOnStatements <= 0.25 || f.lowercaseStart >= 0.5 || f.apostropheFree >= 0.6
        return casual ? casualRegister : "Everyday texts to friends, in their own words."
    }

    static let casualRegister = "Casual texts to friends, in their own words."

    /// What the Writing page says about the learned style: the habits Jott
    /// applies, in plain words, and what else it is used for. Nothing the
    /// user wrote.
    static func summary(_ f: PersonalStyleFingerprint) -> String {
        let s = switches(f)
        var habits: [String] = []
        if let lower = s.lowercaseStart { habits.append(lower ? "lowercase first letter" : "capital first letter") }
        if let drop = s.dropFinalPeriod { habits.append(drop ? "no period at the end" : "a period at the end") }
        if s.dropCommas == true { habits.append("hardly any commas") }
        if s.lowercaseI == true { habits.append("lowercase \u{201C}i\u{201D}") }
        if let drop = s.dropApostrophes { habits.append(drop ? "no apostrophes" : "apostrophes") }
        let use = "Used to match your formatting, and the voice of replies you ask Jott to write."
        guard !habits.isEmpty else { return "Learned from your texts. " + use }
        return "Learned from your texts: " + habits.joined(separator: ", ") + ". " + use
    }

    /// The emoji the user uses often, most first (shown on the Writing page);
    /// none when they hardly use any.
    static func usualEmojis(_ f: PersonalStyleFingerprint) -> [String] {
        guard f.emojiMessages >= emojiMessagesAtLeast else { return [] }
        return f.topEmojis.filter { $0.count >= emojiMinimumCount }.map(\.value)
    }
}
