import Foundation
import NaturalLanguage

/// From sent messages to a stored profile. Pure apart from the lexicon,
/// embedder and name checks passed in; the test runner compiles this file.
enum PersonalStyleLearner {
    /// Fewer sent messages than this say too little about how someone texts.
    static let minimumMessages = 50

    enum Failure: Error, Equatable {
        case tooFewMessages(Int)
    }

    static func learn(from messages: [SentMessage], lexicon: PersonalStyleLexicon,
                      embedder: (any SentenceEmbedder)?, now: Date,
                      looksLikeName: (String) -> Bool = { _ in false },
                      containsName: (String) -> Bool = { _ in false }) -> Result<PersonalStyleProfile, Failure> {
        guard messages.count >= minimumMessages else { return .failure(.tooFewMessages(messages.count)) }
        let fingerprint = PersonalStyleFingerprinting.fingerprint(messages, lexicon: lexicon, looksLikeName: looksLikeName)
        let texts = PersonalStyleExamples.select(from: messages, lexicon: lexicon,
                                                 coinages: Set(fingerprint.frequentWords.map(\.value)),
                                                 containsName: containsName)
        var vectors: [[Float]?] = Array(repeating: nil, count: texts.count)
        if let embedder {
            vectors = texts.map { embedder.vector(for: $0) }
        }
        let embedded = vectors.contains { $0 != nil }
        let examples = texts.enumerated().map { index, text in
            PersonalStyleExample(id: "e\(index)", text: text, vector: vectors[index])
        }
        return .success(PersonalStyleProfile(
            learnedAt: now, analysedCount: messages.count, fingerprint: fingerprint,
            description: PersonalStyleFingerprinting.describe(fingerprint),
            embedding: embedded ? embedder?.identifier : nil, examples: examples))
    }
}

/// Names, by Apple's on-device name tagger. Lower-case texting hides most
/// names from it, which is why the word list does most of the work.
enum PersonalStyleNames {
    /// A single word that the tagger reads as a person, place or organisation when capitalised.
    static func looksLikeName(_ word: String) -> Bool {
        containsName(word.prefix(1).uppercased() + word.dropFirst() + " said hi.")
    }

    static func containsName(_ text: String) -> Bool {
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var found = false
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
                             options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, _ in
            if let tag, [.personalName, .placeName, .organizationName].contains(tag) { found = true }
            return !found
        }
        return found
    }
}

/// The learned style for Polish: loads the profile once from the store,
/// answers `styleHint` from any thread, and is told when the user learns
/// again, removes an example or forgets. The test runner compiles this file.
final class PersonalStyleLibrary: PersonalStyleProviding, @unchecked Sendable {
    static let shared = PersonalStyleLibrary(store: PersonalStyleStore(directory: PersonalStyleStore.defaultDirectory),
                                             makeEmbedder: { NLSentenceEmbedder() })

    let store: PersonalStyleStore
    private let makeEmbedder: () -> (any SentenceEmbedder)?
    private let lock = NSLock()
    private var profile: PersonalStyleProfile?
    private var loaded = false
    private var embedder: (any SentenceEmbedder)?
    private var embedderMade = false

    init(store: PersonalStyleStore, makeEmbedder: @escaping () -> (any SentenceEmbedder)? = { nil }) {
        self.store = store
        self.makeEmbedder = makeEmbedder
    }

    /// The saved profile (read from disk the first time).
    var current: PersonalStyleProfile? {
        lock.lock()
        defer { lock.unlock() }
        if !loaded {
            profile = store.load()
            loaded = true
        }
        return profile
    }

    /// After learning, removing an example or forgetting (nil).
    func replace(with profile: PersonalStyleProfile?) {
        lock.lock()
        self.profile = profile
        loaded = true
        lock.unlock()
    }

    /// The sentence embedding, made once, on first use.
    var sentenceEmbedder: (any SentenceEmbedder)? {
        lock.lock()
        defer { lock.unlock() }
        if !embedderMade {
            embedder = makeEmbedder()
            embedderMade = true
        }
        return embedder
    }

    func styleHint(for kind: AppKind, dictation: String) -> PersonalStyleHint? {
        guard PersonalStyleHints.messagingKinds.contains(kind), let profile = current else { return nil }
        // The embedding is loaded only when examples are wanted.
        return PersonalStyleHints.hint(for: kind, dictation: dictation, profile: profile,
                                       embedder: dictation.isEmpty ? nil : sentenceEmbedder)
    }

    /// Reads the saved style and loads the embedding ahead of a dictation
    /// that Polish will see, so the first one is not slower. Call off the main thread.
    func warm() {
        if current != nil { _ = sentenceEmbedder }
    }
}
