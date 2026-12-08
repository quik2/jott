import Foundation
import NaturalLanguage

/// Turns text into a vector whose closeness means closeness in meaning.
/// `identifier` names the model and its revision: vectors from different
/// identifiers are never compared.
protocol SentenceEmbedder: Sendable {
    var identifier: String { get }
    func vector(for text: String) -> [Float]?
}

/// Apple's on-device English sentence embedding (NaturalLanguage). Nothing
/// is downloaded or sent anywhere; nil where the system has none.
final class NLSentenceEmbedder: SentenceEmbedder, @unchecked Sendable {
    let identifier: String
    private let embedding: NLEmbedding
    private let lock = NSLock()

    init?() {
        guard let embedding = NLEmbedding.sentenceEmbedding(for: .english) else { return nil }
        self.embedding = embedding
        identifier = "apple-sentence-en-\(embedding.revision)"
    }

    func vector(for text: String) -> [Float]? {
        lock.lock()
        defer { lock.unlock() }
        return embedding.vector(for: text)?.map { Float($0) }
    }
}

/// The example bank: a few hundred of the user's own short messages, chosen
/// for variety, that Polish may be shown. Pure apart from the closures
/// passed in; the test runner compiles this file.
enum PersonalStyleExamples {
    static let maxKept = 300
    static let maxWords = 25
    static let maxCharacters = 160

    /// The messages to keep, newest first. Only messages that pass
    /// `PersonalStylePrivacy.isSafeToKeep` untouched, fit on one line, and
    /// (when the word list is available) contain only dictionary words,
    /// texting abbreviations, the user's own coinages, small numbers and
    /// laughter, so names and places stay out. `containsName` is a second
    /// check for names (the app passes `NLTagger`'s).
    static func select(from messages: [SentMessage], lexicon: PersonalStyleLexicon, coinages: Set<String> = [],
                       containsName: (String) -> Bool = { _ in false }, limit: Int = maxKept) -> [String] {
        var seen: Set<String> = []
        var candidates: [(text: String, bucket: String, words: Set<String>)] = []
        for message in messages.sorted(by: { $0.date > $1.date }) {
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.contains(where: \.isNewline), text.count <= maxCharacters else { continue }
            let words = PersonalStyleFingerprinting.words(in: text)
            guard (2...maxWords).contains(words.count) else { continue }
            let key = words.map { $0.lowercased() }.joined(separator: " ")
                + String(text.filter(\.isEmojiLike))
            guard !seen.contains(key), PersonalStylePrivacy.isSafeToKeep(text) else { continue }
            if lexicon.isAvailable, !words.allSatisfy({ isKnown($0, lexicon: lexicon, coinages: coinages) }) { continue }
            guard !containsName(text) else { continue }
            seen.insert(key)
            candidates.append((text, bucket(text, wordCount: words.count), Set(words.map { $0.lowercased() })))
        }
        guard candidates.count > limit else { return candidates.map(\.text) }

        // Places in proportion to how common each kind of message is, at
        // least one for every kind, spread over time within a kind, and
        // no near-repeats.
        var groups: [String: [Int]] = [:]
        for (index, candidate) in candidates.enumerated() { groups[candidate.bucket, default: []].append(index) }
        var quotas = groups.mapValues { max(1, Int((Double(limit) * Double($0.count) / Double(candidates.count)).rounded())) }
        while quotas.values.reduce(0, +) > limit, let largest = quotas.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }) {
            quotas[largest.key] = largest.value - 1
        }
        var chosen: [Int] = []
        for key in groups.keys.sorted() {
            let members = groups[key] ?? [], quota = quotas[key] ?? 0
            guard quota > 0 else { continue }
            let step = Double(members.count) / Double(quota)
            var picked: [Int] = []
            var position = 0.0
            var cursor = 0
            while picked.count < quota, cursor < members.count {
                cursor = max(cursor, Int(position))
                guard cursor < members.count else { break }
                let candidate = members[cursor]
                let repeats = picked.contains { jaccard(candidates[$0].words, candidates[candidate].words) >= 0.7 }
                if !repeats { picked.append(candidate); position += step }
                cursor += 1
            }
            chosen += picked
        }
        return chosen.sorted().prefix(limit).map { candidates[$0].text }
    }

    /// Length, emoji or not, and how the message ends.
    static func bucket(_ text: String, wordCount: Int) -> String {
        let length = wordCount <= 3 ? "a" : wordCount <= 7 ? "b" : wordCount <= 14 ? "c" : "d"
        let emoji = text.contains(where: \.isEmojiLike) ? "e" : "-"
        return length + emoji + "\(PersonalStyleFingerprinting.ending(of: text))"
    }

    /// A word an example may contain.
    static func isKnown(_ word: String, lexicon: PersonalStyleLexicon, coinages: Set<String>) -> Bool {
        let lower = word.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        if lower.allSatisfy(\.isNumber) { return lower.count <= 3 }
        if PersonalStylePrivacy.isTime(lower) { return true }
        let bare = lower.replacingOccurrences(of: "'", with: "")
        if PersonalStyleFingerprinting.abbreviationSet.contains(lower) || PersonalStyleFingerprinting.pronounForms.contains(lower)
            || PersonalStyleFingerprinting.contractions.contains(bare) || coinages.contains(lower) {
            return true
        }
        if lower.range(of: #"^((a?h+a+)+h*|(h+e+)+|l+o+l+|l+m+f?a+o+|x+o+(x+o+)*)$"#, options: .regularExpression) != nil {
            return true
        }
        // "mom's", "don't", "we'll": the word before the apostrophe.
        if let apostrophe = lower.firstIndex(of: "'") {
            let stem = String(lower[..<apostrophe]), suffix = String(lower[lower.index(after: apostrophe)...])
            return ["s", "t", "re", "ve", "ll", "d", "m"].contains(suffix) && (lexicon.isWord(stem) || stem.hasSuffix("n"))
        }
        if lexicon.isWord(lower) { return true }
        // "sooo", "yesss": an elongated word.
        let collapsed = String(lower.reduce(into: [Character]()) { if $0.last != $1 { $0.append($1) } })
        return collapsed != lower && (lexicon.isWord(collapsed) || lexicon.isWord(collapsed + collapsed.suffix(1)))
    }

    static func jaccard(_ a: Set<String>, _ b: Set<String>) -> Double {
        let union = a.union(b).count
        return union == 0 ? 0 : Double(a.intersection(b).count) / Double(union)
    }
}

/// The 3–5 kept messages most like a dictation. With the sentence
/// embedding that made the stored vectors: cosine similarity. Without it
/// (none on this Mac, another revision, no vectors): a fixed lexical
/// similarity of words and letter trigrams. Ties keep the bank's order, so
/// the result is deterministic. Pure apart from the embedder passed in.
enum PersonalStyleRetrieval {
    static func mostSimilar(to text: String, in examples: [PersonalStyleExample], count: Int,
                            embedder: (any SentenceEmbedder)?, embedding: String?) -> [PersonalStyleExample] {
        guard !examples.isEmpty, count > 0 else { return [] }
        var query: [Float]?
        if let embedder, let embedding, embedder.identifier == embedding,
           examples.contains(where: { $0.vector != nil }) {
            query = embedder.vector(for: text)
        }
        let scores: [Double] = examples.map { example in
            if let query, let vector = example.vector, vector.count == query.count { return cosine(query, vector) }
            return lexicalSimilarity(text, example.text) * (query == nil ? 1 : 0.5)
        }
        let order = examples.indices.sorted { scores[$0] != scores[$1] ? scores[$0] > scores[$1] : $0 < $1 }
        var chosen: [Int] = []
        for index in order where chosen.count < count {
            let nearRepeat = chosen.contains { lexicalSimilarity(examples[$0].text, examples[index].text) >= 0.9 }
            if !nearRepeat { chosen.append(index) }
        }
        return chosen.map { examples[$0] }
    }

    static func cosine(_ a: [Float], _ b: [Float]) -> Double {
        var dot = 0.0, na = 0.0, nb = 0.0
        for i in 0..<min(a.count, b.count) {
            let x = Double(a[i]), y = Double(b[i])
            dot += x * y
            na += x * x
            nb += y * y
        }
        return na == 0 || nb == 0 ? 0 : dot / (na.squareRoot() * nb.squareRoot())
    }

    /// Half word overlap (Jaccard), half letter-trigram overlap (Dice), 0...1.
    static func lexicalSimilarity(_ a: String, _ b: String) -> Double {
        let wordsA = Set(PersonalStyleFingerprinting.words(in: a).map { $0.lowercased() })
        let wordsB = Set(PersonalStyleFingerprinting.words(in: b).map { $0.lowercased() })
        let triA = trigrams(a), triB = trigrams(b)
        let dice = triA.isEmpty && triB.isEmpty ? 0 : 2 * Double(triA.intersection(triB).count) / Double(triA.count + triB.count)
        return 0.5 * PersonalStyleExamples.jaccard(wordsA, wordsB) + 0.5 * dice
    }

    private static func trigrams(_ text: String) -> Set<String> {
        let letters = Array("  " + text.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " } + " ")
        guard letters.count >= 3 else { return [] }
        return Set((0...(letters.count - 3)).map { String(letters[$0..<($0 + 3)]) })
    }
}
