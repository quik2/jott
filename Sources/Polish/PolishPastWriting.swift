import Foundation

/// "What they wrote here before": the few texts Jott typed into the same app
/// that are most like this dictation, so the model sees how the user writes
/// there, the names they use and what they write about. Taken from Jott's own
/// history (so "Keep history" bounds it, and no history means none), chosen
/// by sentence-embedding similarity (`PersonalStyleRetrieval`, the texting
/// style's code), with the texting style's privacy filter. Held in memory
/// for one dictation, never stored or logged. Pure; the test runner compiles
/// this file.
enum PastWriting {
    /// One history row's typed text. `id` names the row, for the vector cache.
    struct Candidate: Equatable, Sendable {
        let id: String
        let text: String
    }

    /// How many go with a dictation.
    static let count = 4
    /// Shorter texts say little about how someone writes.
    static let minWords = 6
    /// A longer text is cut at a sentence or word end.
    static let maxCharacters = 400
    /// All of them together, so the prompt stays short.
    static let maxTotalCharacters = 1_200
    /// The newest rows looked at, per app.
    static let maxCandidates = 200
    /// How much of the dictation is embedded to find similar texts.
    static let maxQueryCharacters = 300

    /// The rows that may be shown: long enough, and nothing the texting
    /// style would never keep (money, codes, links, addresses, secrets).
    static func usable(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return PolishText.words(trimmed).count >= minWords && PersonalStylePrivacy.isSafeToKeep(trimmed)
    }

    /// The texts to show for `dictation`, most like it first. `vector` gives
    /// a candidate's embedding (from a cache); without an embedder the
    /// texting style's lexical similarity is used.
    static func select(for dictation: String, from candidates: [Candidate], embedder: (any SentenceEmbedder)?,
                       isUsable: (Candidate) -> Bool = { usable($0.text) },
                       vector: (Candidate) -> [Float]? = { _ in nil }) -> [String] {
        let examples = candidates.filter(isUsable).map {
            PersonalStyleExample(id: $0.id, text: $0.text, vector: embedder == nil ? nil : vector($0))
        }
        // The opening is enough to say what the dictation is about, and the
        // embedding's time grows with the text (a long dictation took 0.3 s whole).
        let similar = PersonalStyleRetrieval.mostSimilar(to: String(dictation.prefix(maxQueryCharacters)), in: examples, count: count,
                                                         embedder: embedder, embedding: embedder?.identifier)
        var chosen: [String] = []
        var total = 0
        for example in similar {
            let text = shortened(example.text)
            guard total + text.count <= maxTotalCharacters else { continue }
            chosen.append(text)
            total += text.count
        }
        return chosen
    }

    /// Names and terms the user typed in this app before, most used first:
    /// a capitalised word inside a sentence ("Supabase", "Maya"), a word
    /// with a capital or digit inside ("iPhone", "PolishEval", "GPT4"), an
    /// identifier ("user_id", "config.json"). A term needs two texts, and
    /// the Dictionary's words (already in the brief) are left out. This is
    /// what past writing is good for: spelling. Its sentences are never
    /// shown, because the model copied them (wording, slang, a prose format
    /// over a spoken list). Picked without the dictation, so the model
    /// reads it while the user speaks.
    static func terms(in texts: [String], excluding dictionary: [String] = [],
                      limit: Int = PolishPrompt.Context.maxTerms) -> [String] {
        let skip = Set(dictionary.map { $0.lowercased() }).union(["i", "i'm", "i'll", "i'd", "i've", "ok", "okay"])
        var count: [String: Int] = [:]
        var order: [String] = []
        for text in texts.prefix(maxCandidates) {
            let ns = text as NSString
            var seen: Set<String> = []
            for match in termPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                var word = ns.substring(with: match.range)
                if word.hasSuffix("'s") || word.hasSuffix("\u{2019}s") { word = String(word.dropLast(2)) }
                guard isTerm(word, sentenceStart: startsSentence(ns, at: match.range.location)),
                      !skip.contains(word.lowercased()), seen.insert(word).inserted else { continue }
                if count[word] == nil { order.append(word) }
                count[word, default: 0] += 1
            }
        }
        return order.enumerated()
            .filter { count[$0.element, default: 0] >= 2 }
            .sorted { count[$0.element]! != count[$1.element]! ? count[$0.element]! > count[$1.element]! : $0.offset < $1.offset }
            .prefix(limit).map(\.element)
    }

    private static let termPattern = try! NSRegularExpression(
        pattern: "(?<![\\p{L}\\p{N}_@/.])[\\p{L}][\\p{L}\\p{N}_]*(?:[.'\u{2019}][\\p{L}\\p{N}_]+)*")

    /// A name or term: a capital inside, a capital first outside a
    /// sentence's start, a digit or "_" inside, or a dotted name. Never an
    /// address, a long token or anything with four or more digits.
    private static func isTerm(_ word: String, sentenceStart: Bool) -> Bool {
        guard word.count >= 2, word.count <= 30, word.filter(\.isNumber).count < 4 else { return false }
        let inner = word.dropFirst()
        if inner.contains(where: \.isUppercase) && inner.contains(where: \.isLowercase) { return true }
        if word.count >= 2, word.allSatisfy({ $0.isUppercase || $0.isNumber }), word.contains(where: \.isLetter) {
            return word.count <= 6
        }
        if word.contains("_") { return true }
        if word.contains("."), word.split(separator: ".").allSatisfy({ $0.count >= 2 }) { return true }
        if inner.contains(where: \.isNumber), word.first?.isLetter == true { return true }
        return word.first?.isUppercase == true && !sentenceStart
    }

    /// After a sentence's end, at a line's start (past a list marker such as
    /// "- " or "2. "), or at the text's start.
    private static func startsSentence(_ text: NSString, at location: Int) -> Bool {
        let before = text.substring(to: location)
        let line = before.split(separator: "\n", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        if line.allSatisfy({ " \t-*\u{2022}>#()\"'.0123456789".contains($0) }) { return true }
        let last = before.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'(\u{201C}\u{2018}")).last
        return last.map { ".!?:".contains($0) } ?? true
    }

    /// At most `maxCharacters`, ending at a sentence end when there is one
    /// in the second half, else at a word end, with an ellipsis.
    static func shortened(_ text: String) -> String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard flat.count > maxCharacters else { return flat }
        let head = String(flat.prefix(maxCharacters))
        if let end = head.lastIndex(where: { ".?!".contains($0) }), head.distance(from: head.startIndex, to: end) >= maxCharacters / 2 {
            return String(head[...end])
        }
        let cut = head.lastIndex(of: " ").map { String(head[..<$0]) } ?? head
        return cut + "\u{2026}"
    }
}

/// The app's side: the embedding of each history row, computed once and kept
/// in memory only, so a dictation pays for its own text's embedding and a
/// few hundred dot products (a few milliseconds). Safe to call from any thread.
final class PastWritingLibrary: @unchecked Sendable {
    static let shared = PastWritingLibrary(embedder: { PersonalStyleLibrary.shared.sentenceEmbedder })

    private let embedder: () -> (any SentenceEmbedder)?
    private let lock = NSLock()
    /// Per row and text: whether it may be shown, and its vector.
    private var cache: [String: (usable: Bool, vector: [Float]?)] = [:]
    static let maxCached = 3_000

    init(embedder: @escaping () -> (any SentenceEmbedder)?) {
        self.embedder = embedder
    }

    /// Checks and embeds the candidates not seen yet (while the user speaks).
    func warm(_ candidates: [PastWriting.Candidate]) {
        let embedder = embedder()
        for candidate in candidates { _ = entry(candidate, embedder) }
    }

    func examples(for dictation: String, from candidates: [PastWriting.Candidate]) -> [String] {
        guard !candidates.isEmpty else { return [] }
        let embedder = embedder()
        return PastWriting.select(for: dictation, from: candidates, embedder: embedder,
                                  isUsable: { self.entry($0, embedder).usable },
                                  vector: { self.entry($0, embedder).vector })
    }

    /// Forgets everything (history cleared).
    func clear() {
        lock.withLock { cache = [:] }
    }

    private func entry(_ candidate: PastWriting.Candidate, _ embedder: (any SentenceEmbedder)?) -> (usable: Bool, vector: [Float]?) {
        // A Retry can change a row's text, so the text is part of the key.
        let key = candidate.id + "\u{1F}" + candidate.text
        if let cached = lock.withLock({ cache[key] }), !cached.usable || cached.vector != nil || embedder == nil {
            return cached
        }
        let usable = PastWriting.usable(candidate.text)
        let entry = (usable: usable, vector: usable ? embedder?.vector(for: candidate.text) : nil)
        lock.withLock {
            if cache.count >= Self.maxCached { cache = [:] }
            cache[key] = entry
        }
        return entry
    }
}
