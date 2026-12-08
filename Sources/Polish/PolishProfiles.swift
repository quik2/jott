import Foundation

/// How Polish writes for one kind of place the text goes: how much the model
/// may change, a sentence of guidance for it, and two switches carried out
/// afterwards by the Style rules. Pure; the test runner compiles this file.
struct PolishProfile: Codable, Equatable {
    enum EditLevel: String, Codable, CaseIterable {
        /// No model: the rule-cleaned text, as with Polish off.
        case none
        /// Punctuation, capitals, deleting fillers, repeats and retracted
        /// words, and putting right a clearly mis-heard word. No word is added
        /// or reworded (`PolishProjection.Level.light`).
        case light
        /// Light, plus the short list of word normalisations ("gonna" →
        /// "going to", a/an, spoken numbers → digits, a clearly mis-heard
        /// word or Dictionary term), list lines and sentence breaks. Still
        /// no meaning change: the guard is the same at every level.
        case full
    }

    var editLevel: EditLevel
    /// Plain English given to the model with each dictation (see
    /// `PolishPrompt.request`). It can only steer what the checks allow.
    var instructions: String
    /// Lower-case sentence starts (Very casual), with its usual exceptions
    /// (I, names, acronyms, Dictionary words).
    var lowercaseStart: Bool
    /// No full stop at the very end (Casual).
    var dropFinalPeriod: Bool
}

/// The defaults, by where the text goes, and their storage.
///
/// The defaults are tuned here and nowhere else. The keys are the app kinds'
/// stored names (`AppKind.rawValue`) plus "terminal", a part of "ai".
enum PolishProfiles {
    static let personal = "personal", work = "work", email = "email", ai = "ai", terminal = "terminal", other = "other"
    static let ids = [personal, work, email, ai, terminal, other]

    static let defaults: [String: PolishProfile] = [
        // Texting: the user's casual tone, lightly cleaned.
        personal: PolishProfile(
            editLevel: .light,
            instructions: "This is a text message to a friend. Keep it casual and short, exactly in the speaker's words.",
            lowercaseStart: true, dropFinalPeriod: true),
        work: PolishProfile(
            editLevel: .full,
            instructions: "This is a message to colleagues in a work chat. Make it read clearly and professionally.",
            lowercaseStart: false, dropFinalPeriod: false),
        email: PolishProfile(
            editLevel: .full,
            instructions: "This is an email. Use complete sentences and full punctuation.",
            lowercaseStart: false, dropFinalPeriod: false),
        // An AI or a compiler reads this: change as little as possible.
        ai: PolishProfile(
            editLevel: .light,
            instructions: "This is a prompt for an AI assistant or a code editor. Change as little as possible: punctuation, capitals and clearly mis-heard words only. Keep code, commands, file names and technical terms exactly as said.",
            lowercaseStart: false, dropFinalPeriod: false),
        terminal: PolishProfile(
            editLevel: .light,
            instructions: "This is typed into a terminal, often to an AI coding assistant. Change as little as possible: punctuation, capitals and clearly mis-heard words only. Keep code, commands, file names and technical terms exactly as said.",
            lowercaseStart: false, dropFinalPeriod: true),
        // Documents, notes, browsers and everything else: a real clean-up.
        other: PolishProfile(
            editLevel: .full,
            instructions: "This is for a document or a note. Punctuate it fully and split run-on sentences.",
            lowercaseStart: false, dropFinalPeriod: false),
    ]

    /// The profile's key for the app the text goes to (bundle identifier only).
    static func id(forBundleIdentifier identifier: String?) -> String {
        if AppKindTable.isTerminal(identifier) { return terminal }
        return AppKindTable.kind(forBundleIdentifier: identifier).rawValue
    }

    static func profile(forBundleIdentifier identifier: String?, in profiles: [String: PolishProfile] = defaults) -> PolishProfile {
        let id = id(forBundleIdentifier: identifier)
        return profiles[id] ?? defaults[id] ?? defaults[other]!
    }

    // MARK: - Storage

    /// UserDefaults key: JSON `{"version": 1, "profiles": {"personal": {...}, ...}}`.
    /// Missing, unreadable or another version means the defaults; a stored
    /// profile replaces the default of its key only.
    static let storageKey = "polish_profiles"
    static let version = 1

    private struct Stored: Codable {
        var version: Int
        var profiles: [String: PolishProfile]
    }

    static func load(_ data: Data?) -> [String: PolishProfile] {
        guard let data, let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.version == version else {
            return defaults
        }
        return defaults.merging(stored.profiles.filter { ids.contains($0.key) }) { _, saved in saved }
    }

    static func encode(_ profiles: [String: PolishProfile]) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(Stored(version: version, profiles: profiles))) ?? Data()
    }

    // MARK: - Style

    /// The Style that carries a profile's switches: lower-case starts are
    /// Very casual, a dropped final full stop is Casual. The Style rules
    /// change capitals and punctuation only and are tested on their own.
    static func style(of profile: PolishProfile) -> DictationStyle {
        style(lowercaseStart: profile.lowercaseStart, dropFinalPeriod: profile.dropFinalPeriod)
    }

    static func style(lowercaseStart: Bool, dropFinalPeriod: Bool) -> DictationStyle {
        if lowercaseStart { return .veryCasual }
        if dropFinalPeriod { return .casual }
        return .formal
    }

    /// The user's Style for the kind of app, or the profile's, whichever is
    /// more casual: a Style the user chose is never undone by Polish.
    static func combined(_ chosen: DictationStyle, _ profile: PolishProfile) -> DictationStyle {
        combined(chosen, style(of: profile))
    }

    /// The more casual of two Styles. The same rule serves the user's
    /// texting style (`StyleStep`): it can make a Style more casual, never less.
    static func combined(_ chosen: DictationStyle, _ other: DictationStyle) -> DictationStyle {
        let rank: [DictationStyle: Int] = [.formal: 0, .casual: 1, .veryCasual: 2]
        return (rank[other] ?? 0) > (rank[chosen] ?? 0) ? other : chosen
    }
}
