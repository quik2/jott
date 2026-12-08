import Foundation

/// English words, for telling the user's own coinages ("hahaha", "yesss")
/// from dictionary words, and dictionary words from names. Read from the
/// system's word list (`/usr/share/dict/words`, Webster's Second, and
/// `propernames`), which every Mac has; empty when it is missing, and then
/// Jot simply lists no coinages and keeps fewer examples.
struct PersonalStyleLexicon: Sendable {
    /// Lower-case words.
    let words: Set<String>
    /// Lower-cased entries the lists only ever write with a capital: names.
    let names: Set<String>

    init(words: Set<String>, names: Set<String> = []) {
        self.words = words
        self.names = names.subtracting(words)
    }

    static let empty = PersonalStyleLexicon(words: [])

    var isAvailable: Bool { !words.isEmpty }

    static func system(wordsPath: String = "/usr/share/dict/words",
                       namesPath: String = "/usr/share/dict/propernames") -> PersonalStyleLexicon {
        var words: Set<String> = [], names: Set<String> = []
        for path in [wordsPath, namesPath] {
            guard let list = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            for line in list.split(whereSeparator: \.isNewline) {
                let entry = line.trimmingCharacters(in: .whitespaces)
                guard let first = entry.first else { continue }
                if first.isUppercase { names.insert(entry.lowercased()) } else { words.insert(entry) }
            }
        }
        return PersonalStyleLexicon(words: words.union(informal), names: names)
    }

    /// Everyday words the 1934 list lacks. Known words, never "coinages".
    static let informal: Set<String> = [
        "ok", "okay", "yeah", "yea", "yep", "yup", "nah", "nope", "hey", "hi", "gonna", "wanna", "gotta", "kinda",
        "sorta", "email", "emails", "online", "app", "apps", "wifi", "phone", "text", "texts", "texting", "lunch",
        "tonight", "today", "tomorrow", "weekend", "awesome", "cool", "sorry", "thanks", "yes", "no", "haha", "lol",
        "omg", "hmm", "um", "uh", "oh", "ah", "aw", "ooh", "wow", "yay", "ugh", "btw", "tv", "pm", "am", "vs",
    ]

    /// A dictionary word, allowing regular inflections ("texts", "texted",
    /// "texting", "happier", "tried").
    func isWord(_ lower: String) -> Bool {
        if words.contains(lower) { return true }
        for (suffix, replacement) in Self.inflections where lower.count > suffix.count + 1 && lower.hasSuffix(suffix) {
            let stem = String(lower.dropLast(suffix.count))
            if words.contains(stem + replacement) { return true }
            // A doubled final consonant ("stopped", "running").
            if replacement.isEmpty, let last = stem.last, stem.dropLast().last == last, words.contains(String(stem.dropLast())) {
                return true
            }
        }
        return false
    }

    func isName(_ lower: String) -> Bool { names.contains(lower) && !isWord(lower) }

    private static let inflections: [(String, String)] = [
        ("ies", "y"), ("ied", "y"), ("es", ""), ("s", ""), ("ed", ""), ("ed", "e"), ("d", ""), ("ing", ""),
        ("ing", "e"), ("er", ""), ("er", "e"), ("est", ""), ("ly", ""), ("ier", "y"), ("iest", "y"), ("ily", "y"),
    ]
}

/// The fingerprint and its plain-English description. Pure; the test runner
/// compiles this file.
enum PersonalStyleFingerprinting {
    static let topEmojiCount = 12
    static let frequentWordCount = 8
    /// Messages within this many seconds of the user's previous one in the
    /// same conversation count as one thought sent in pieces.
    static let splitSeconds: TimeInterval = 60

    /// Texting abbreviations Jot looks for, with the phrase each stands for
    /// when it stands for exactly one (lower case, apostrophes as typed).
    static let abbreviations: [(String, String?)] = [
        ("rn", "right now"), ("tmrw", "tomorrow"), ("tmr", "tomorrow"), ("tmw", "tomorrow"),
        ("lmk", "let me know"), ("idk", "i don't know"), ("idc", "i don't care"), ("btw", "by the way"),
        ("omw", "on my way"), ("bc", "because"), ("cuz", "because"), ("pls", "please"), ("plz", "please"),
        ("thx", "thanks"), ("ty", "thank you"), ("np", "no problem"), ("tbh", "to be honest"),
        ("imo", "in my opinion"), ("nvm", "never mind"), ("jk", "just kidding"), ("hbu", "how about you"),
        ("wbu", "what about you"), ("wdym", "what do you mean"), ("ofc", "of course"),
        ("asap", "as soon as possible"), ("fyi", "for your information"), ("ttyl", "talk to you later"),
        ("brb", "be right back"), ("omg", "oh my god"), ("ily", "i love you"), ("u", "you"),
        ("tho", "though"), ("ppl", "people"), ("prob", "probably"), ("probs", "probably"),
        ("def", "definitely"), ("obv", "obviously"), ("rly", "really"), ("sry", "sorry"), ("abt", "about"),
        ("bday", "birthday"),
        ("lol", nil), ("lmao", nil), ("lmfao", nil), ("rofl", nil), ("ngl", nil), ("fr", nil), ("smh", nil),
        ("ikr", nil), ("irl", nil), ("wyd", nil), ("wya", nil), ("gtg", nil), ("hmu", nil), ("ig", nil),
        ("istg", nil), ("idek", nil), ("ttys", nil), ("gn", nil), ("gm", nil), ("kk", nil), ("k", nil),
        ("ur", nil), ("wtf", nil), ("af", nil), ("nm", nil), ("ya", nil), ("yk", nil), ("bet", nil),
    ]

    static let abbreviationSet = Set(abbreviations.map(\.0))

    /// The pronoun "I", in every form a texter writes it.
    static let pronounForms: Set<String> = ["i", "i'm", "im", "i'll", "i'd", "i've", "ive"]

    /// Contractions, keyed by their apostrophe-free spelling. Spellings that
    /// are also words ("well", "were", "its", "wont", "ill", "id", "lets") are left out.
    static let contractions: Set<String> = [
        "dont", "cant", "didnt", "doesnt", "isnt", "wasnt", "arent", "werent", "havent", "hasnt", "hadnt",
        "wouldnt", "couldnt", "shouldnt", "im", "ive", "youre", "youve", "youll", "theyre", "theyve", "thats",
        "whats", "theres", "hes", "shes", "aint", "wouldve", "couldve", "shouldve",
    ]

    // MARK: - Fingerprint

    static func fingerprint(_ messages: [SentMessage], lexicon: PersonalStyleLexicon,
                            looksLikeName: (String) -> Bool = { _ in false }) -> PersonalStyleFingerprint {
        let n = max(messages.count, 1)
        var lowerStarts = 0, letterStarts = 0
        var fullStop = 0, question = 0, exclamation = 0, emojiEnd = 0, bare = 0
        var pronouns = 0, lowerPronouns = 0
        var contractionsSeen = 0, apostropheFree = 0
        var emojiMessages = 0, emojiTotal = 0
        var emojiCounts: [String: Int] = [:], emojiMessageCounts: [String: Int] = [:]
        var tokenCounts: [String: Int] = [:], tokenMessages: [String: Int] = [:]
        var tokenConversations: [String: Set<Int64>] = [:]
        var tokenCapitalizedInside: [String: Int] = [:], tokenInside: [String: Int] = [:]
        var dictionaryInside = 0, dictionaryCapitalizedInside = 0
        var wordCounts: [Int] = []
        var commas = 0, commaMessages = 0
        var normalizedTexts: [String] = []
        normalizedTexts.reserveCapacity(messages.count)

        for message in messages {
            let text = message.text
            let tokens = words(in: text)
            wordCounts.append(tokens.count)
            normalizedTexts.append(normalizedForPhrases(text))
            let c = text.filter { $0 == "," }.count
            commas += c
            if c > 0 { commaMessages += 1 }

            // Capital or not at the start.
            if let first = tokens.first, text.first?.isLetter == true {
                let lower = first.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
                let capitals = first.filter(\.isUppercase).count
                if !pronounForms.contains(lower), !(capitals >= 2), !lexicon.isName(lower) {
                    letterStarts += 1
                    if first.first?.isLowercase == true { lowerStarts += 1 }
                }
            }

            // The end.
            switch ending(of: text) {
            case .fullStop: fullStop += 1
            case .question: question += 1
            case .exclamation: exclamation += 1
            case .emoji: emojiEnd += 1
            case .bare: bare += 1
            case .other: break
            }

            // Emoji.
            var seen: Set<String> = []
            for character in text where character.isEmojiLike {
                let key = String(character)
                emojiCounts[key, default: 0] += 1
                emojiTotal += 1
                seen.insert(key)
            }
            if !seen.isEmpty { emojiMessages += 1 }
            for key in seen { emojiMessageCounts[key, default: 0] += 1 }

            // Words.
            var messageTokens: Set<String> = []
            for (index, token) in tokens.enumerated() {
                let plain = token.replacingOccurrences(of: "\u{2019}", with: "'")
                let lower = plain.lowercased()
                if pronounForms.contains(lower) {
                    pronouns += 1
                    if plain.first == "i" { lowerPronouns += 1 }
                }
                let bareSpelling = lower.replacingOccurrences(of: "'", with: "")
                if contractions.contains(bareSpelling) {
                    contractionsSeen += 1
                    if !lower.contains("'") { apostropheFree += 1 }
                }
                tokenCounts[lower, default: 0] += 1
                messageTokens.insert(lower)
                if let conversation = message.conversation { tokenConversations[lower, default: []].insert(conversation) }
                if index > 0 {
                    let capitalized = token.first?.isUppercase == true
                    tokenInside[lower, default: 0] += 1
                    if capitalized { tokenCapitalizedInside[lower, default: 0] += 1 }
                    if lexicon.words.contains(lower), !pronounForms.contains(lower) {
                        dictionaryInside += 1
                        if capitalized { dictionaryCapitalizedInside += 1 }
                    }
                }
            }
            for token in messageTokens { tokenMessages[token, default: 0] += 1 }
        }

        let total = Double(n)
        let topEmojis = emojiCounts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(topEmojiCount)
            .map { PersonalStyleCount(value: $0.key, count: $0.value, share: Double(emojiMessageCounts[$0.key] ?? 0) / total) }

        // Abbreviations, and how often their phrase was written out instead.
        var abbreviationUses: [PersonalStyleAbbreviation] = []
        var groupAbbreviated: [String: Int] = [:]
        for (abbreviation, expansion) in abbreviations {
            let count = tokenCounts[abbreviation] ?? 0
            guard count > 0 else { continue }
            if let expansion { groupAbbreviated[expansion, default: 0] += count }
            abbreviationUses.append(PersonalStyleAbbreviation(abbreviation: abbreviation, count: count,
                                                              expansion: expansion, rate: nil))
        }
        var expansionCounts: [String: Int] = [:]
        for expansion in Set(abbreviationUses.compactMap(\.expansion)) {
            let pattern = phrasePattern(expansion)
            expansionCounts[expansion] = normalizedTexts.reduce(0) {
                $0 + pattern.numberOfMatches(in: $1, range: NSRange($1.startIndex..., in: $1))
            }
        }
        abbreviationUses = abbreviationUses.map { use in
            var use = use
            if let expansion = use.expansion {
                let abbreviated = groupAbbreviated[expansion] ?? use.count
                use.rate = Double(abbreviated) / Double(abbreviated + (expansionCounts[expansion] ?? 0))
            }
            return use
        }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.abbreviation < $1.abbreviation }

        // Coinages: frequent, in no dictionary, used across conversations,
        // not written with a capital more than the user's ordinary words are.
        let baseline = dictionaryInside > 0 ? Double(dictionaryCapitalizedInside) / Double(dictionaryInside) : 0
        let knowsConversations = messages.contains { $0.conversation != nil }
        let frequentWords: [PersonalStyleCount] = lexicon.isAvailable ? tokenCounts.compactMap { token, count in
            guard count >= 10, Double(tokenMessages[token] ?? 0) / total >= 0.002,
                  (2...12).contains(token.count), token.allSatisfy(\.isLetter),
                  !abbreviationSet.contains(token), !contractions.contains(token), !pronounForms.contains(token),
                  !lexicon.isWord(token), !lexicon.isName(token), !looksLikeName(token) else { return nil }
            if knowsConversations, (tokenConversations[token]?.count ?? 0) < 3 { return nil }
            if let inside = tokenInside[token], inside > 0 {
                let capitalizedShare = Double(tokenCapitalizedInside[token] ?? 0) / Double(inside)
                if capitalizedShare > max(0.3, 3 * baseline) { return nil }
            }
            return PersonalStyleCount(value: token, count: count, share: Double(tokenMessages[token] ?? 0) / total)
        }
        .sorted { $0.count != $1.count ? $0.count > $1.count : $0.value < $1.value }
        .prefix(frequentWordCount).map { $0 } : []

        let lengths = wordCounts.filter { $0 > 0 }.sorted()
        let statements = fullStop + bare
        return PersonalStyleFingerprint(
            messageCount: messages.count,
            lowercaseStart: letterStarts > 0 ? Double(lowerStarts) / Double(letterStarts) : 0,
            endsWithFullStop: Double(fullStop) / total,
            endsWithQuestion: Double(question) / total,
            endsWithExclamation: Double(exclamation) / total,
            endsWithEmoji: Double(emojiEnd) / total,
            endsBare: Double(bare) / total,
            fullStopOnStatements: statements > 0 ? Double(fullStop) / Double(statements) : 0,
            lowercaseI: pronouns > 0 ? Double(lowerPronouns) / Double(pronouns) : 0,
            pronounCount: pronouns,
            apostropheFree: contractionsSeen > 0 ? Double(apostropheFree) / Double(contractionsSeen) : 0,
            contractionCount: contractionsSeen,
            emojiMessages: Double(emojiMessages) / total,
            emojiPerMessage: Double(emojiTotal) / total,
            topEmojis: topEmojis,
            abbreviations: abbreviationUses,
            frequentWords: frequentWords,
            medianWords: percentile(lengths, 0.5),
            p25Words: percentile(lengths, 0.25),
            p75Words: percentile(lengths, 0.75),
            p90Words: percentile(lengths, 0.9),
            splitShare: Double(splits(messages)) / total,
            commasPerMessage: Double(commas) / total,
            commaMessages: Double(commaMessages) / total)
    }

    // MARK: - Description

    /// One sentence for Polish's prompt and the Style page, e.g. "Writes in
    /// lowercase, almost never ends with a full stop, uses ‘rn’, ‘tmrw’;
    /// uses emoji rarely (😭, 💀); usually 6–12 words."
    static func describe(_ f: PersonalStyleFingerprint) -> String {
        var habits: [String] = []
        let lowerI = f.pronounCount >= PersonalStyleHints.minimumUses && f.lowercaseI >= PersonalStyleHints.lowercaseIAt
        if f.lowercaseStart >= PersonalStyleHints.lowercaseStartAt {
            habits.append(lowerI ? "writes in lowercase, even \u{2018}i\u{2019}" : "writes in lowercase")
        } else if f.lowercaseStart >= 0.5 {
            habits.append("often starts messages in lowercase")
        } else if f.lowercaseStart <= 0.2 {
            habits.append("starts messages with a capital letter")
        }
        if f.fullStopOnStatements <= 0.05 {
            habits.append("almost never ends with a full stop")
        } else if f.fullStopOnStatements <= 0.25 {
            habits.append("rarely ends with a full stop")
        } else if f.fullStopOnStatements >= 0.6 {
            habits.append("usually ends with a full stop")
        }
        if f.endsWithExclamation >= 0.25 { habits.append("often ends with \u{2018}!\u{2019}") }
        if f.contractionCount >= PersonalStyleHints.minimumUses && f.apostropheFree >= 0.6 {
            habits.append("leaves out apostrophes (dont, im)")
        }
        if f.commaMessages <= 0.05 && f.medianWords >= 4 { habits.append("hardly uses commas") }
        let abbreviations = f.abbreviations.filter { $0.count >= 3 && $0.count >= f.messageCount / 500 }.prefix(5)
        if !abbreviations.isEmpty {
            habits.append("uses " + abbreviations.map { "\u{2018}\($0.abbreviation)\u{2019}" }.joined(separator: ", "))
        }
        let coinages = f.frequentWords.prefix(3)
        if !coinages.isEmpty {
            habits.append("writes " + coinages.map { "\u{2018}\($0.value)\u{2019}" }.joined(separator: ", "))
        }

        var parts: [String] = []
        if !habits.isEmpty { parts.append(habits.joined(separator: ", ")) }
        let shown = f.topEmojis.prefix(3).map(\.value).joined(separator: ", ")
        switch f.emojiMessages {
        case ..<PersonalStyleHints.emojiMessagesAtLeast: parts.append("hardly ever uses emoji")
        case ..<0.1: parts.append("uses emoji rarely (\(shown))")
        case ..<0.3: parts.append("uses emoji sometimes (\(shown))")
        default: parts.append("uses emoji often (\(shown))")
        }
        var length = lengthPhrase(f)
        if f.splitShare >= 0.3 { length += ", often over several messages in a row" }
        parts.append(length)
        let sentence = parts.joined(separator: "; ") + "."
        return sentence.prefix(1).uppercased() + sentence.dropFirst()
    }

    static func lengthPhrase(_ f: PersonalStyleFingerprint) -> String {
        let low = Int(f.p25Words.rounded()), high = Int(f.p75Words.rounded())
        if high <= 2 { return "usually a word or two" }
        if low == high { return "usually about \(low) words" }
        return "usually \(max(low, 1))\u{2013}\(high) words"
    }

    // MARK: - Pieces

    enum Ending { case fullStop, question, exclamation, emoji, bare, other }

    static func ending(of text: String) -> Ending {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return .other }
        if last.isEmojiLike { return .emoji }
        switch last {
        case ".": return trimmed.hasSuffix("..") ? .other : .fullStop
        case "?": return .question
        case "!": return .exclamation
        default: return last.isLetter || last.isNumber ? .bare : .other
        }
    }

    private static let wordPattern = try! NSRegularExpression(pattern: "[\\p{L}\\p{N}]+(?:['\u{2019}][\\p{L}]+)*")

    /// Words, with their apostrophes, as written.
    static func words(in text: String) -> [String] {
        let ns = text as NSString
        return wordPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    /// Lower case with straight apostrophes, for counting phrases.
    static func normalizedForPhrases(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
    }

    /// A phrase as whole words, its apostrophes optional ("i don'?t know").
    static func phrasePattern(_ phrase: String) -> NSRegularExpression {
        let body = phrase.split(separator: " ").map { word in
            NSRegularExpression.escapedPattern(for: String(word)).replacingOccurrences(of: "'", with: "['\u{2019}]?")
        }.joined(separator: "\\s+")
        return try! NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}'\u{2019}])" + body + "(?![\\p{L}\\p{N}'\u{2019}])",
                                        options: [.caseInsensitive])
    }

    /// Messages that came within `splitSeconds` of the previous one in the same conversation.
    static func splits(_ messages: [SentMessage]) -> Int {
        var byConversation: [Int64: [Date]] = [:]
        for message in messages { byConversation[message.conversation ?? -1, default: []].append(message.date) }
        var count = 0
        for dates in byConversation.values {
            let sorted = dates.sorted()
            for (previous, next) in zip(sorted, sorted.dropFirst()) where next.timeIntervalSince(previous) <= splitSeconds {
                count += 1
            }
        }
        return count
    }

    /// Nearest-rank percentile of sorted values; 0 when empty.
    static func percentile(_ sorted: [Int], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let rank = Int((p * Double(sorted.count)).rounded(.up))
        return Double(sorted[min(max(rank, 1), sorted.count) - 1])
    }
}
