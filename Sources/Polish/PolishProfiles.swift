import Foundation

/// Where the text goes, for Polish: a sentence describing the place, given
/// to the model with each dictation (`PolishPrompt.Context`). It describes
/// the setting; it is not a rule. Capitals and punctuation are the user's
/// Style for the kind of app (and their texting style), never the profile's.
/// Pure; the test runner compiles this file.
struct PolishProfile: Codable, Equatable {
    /// The place in plain English ("A work chat with colleagues.").
    var setting: String
    /// The place shows Markdown, so code may be written in backticks
    /// (`PolishStep.withoutMarkup`); everywhere else Jott types plain text.
    var showsCode = false
}

/// The defaults, by where the text goes, and their storage.
///
/// The defaults are tuned here and nowhere else. The keys are the app kinds'
/// stored names (`AppKind.rawValue`) plus "terminal", a part of "ai".
enum PolishProfiles {
    static let personal = "personal", work = "work", email = "email", ai = "ai", terminal = "terminal", other = "other"
    static let ids = [personal, work, email, ai, terminal, other]

    static let defaults: [String: PolishProfile] = [
        personal: PolishProfile(setting: "A text message to a friend."),
        work: PolishProfile(setting: "A work chat with colleagues, where people are mentioned with @."),
        email: PolishProfile(setting: "An email: the greeting on a line of its own, then the message."),
        ai: PolishProfile(setting: "A prompt for an AI assistant or a code editor, which shows Markdown: code in backticks.",
                          showsCode: true),
        terminal: PolishProfile(setting: "A terminal, usually a prompt for an AI coding assistant, which shows Markdown: code in backticks.",
                                showsCode: true),
        other: PolishProfile(setting: "A document, a note, or text in a web page or app."),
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

    /// UserDefaults key: JSON `{"version": 2, "profiles": {"personal": {...}, ...}}`.
    /// Version 1 (edit levels, instructions and Style switches) is read as the defaults.
    /// Missing, unreadable or another version means the defaults; a stored
    /// profile replaces the default of its key only.
    static let storageKey = "polish_profiles"
    static let version = 2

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
}
