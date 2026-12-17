import Foundation

// Plain value types the UI is defined against. No AppKit or SwiftUI here.

/// One dictation, as the window shows it.
struct DictationEntry: Identifiable, Hashable, Sendable {
    /// What came of the dictation. Only `.normal` entries have text; the
    /// others are kept recordings that came back empty and can be retried.
    enum Status: Hashable, Sendable {
        case normal, nothingHeard, failed
    }

    let id: UUID
    let date: Date
    /// The final text that was typed into the app ("" unless `.normal`).
    let text: String
    /// Name of the app it was typed into, if known ("Mail").
    let appName: String?
    /// Bundle identifier of that app, used only to draw its icon.
    let appBundleID: String?
    /// Length of the recording. Needed for speaking speed and time saved;
    /// entries without it count toward words only.
    let audioSeconds: Double?
    /// Time actually spent speaking (silence left out); nil for older entries.
    let speechSeconds: Double?
    let words: Int
    /// What the speech model heard before cleanup, replacements and style.
    /// Shown as "Original" when it differs from `text`.
    let rawText: String?
    let status: Status
    /// The recording is still on this Mac, so the engine can run again.
    let canRetry: Bool

    init(id: UUID = UUID(), date: Date, text: String, appName: String? = nil,
         appBundleID: String? = nil, audioSeconds: Double? = nil, speechSeconds: Double? = nil, words: Int? = nil,
         rawText: String? = nil, status: Status = .normal, canRetry: Bool = false) {
        self.id = id
        self.date = date
        self.text = text
        self.appName = appName
        self.appBundleID = appBundleID
        self.audioSeconds = audioSeconds
        self.speechSeconds = speechSeconds
        self.words = words ?? DictationEntry.countWords(text)
        self.rawText = rawText
        self.status = status
        self.canRetry = canRetry
    }

    /// The original differs from the shown text (both trimmed), so an
    /// expanded row has something more to show.
    var originalToShow: String? {
        guard status == .normal, let raw = rawText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty, raw != text.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return raw
    }

    static func countWords(_ text: String) -> Int {
        var count = 0
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in
            count += 1
        }
        return count
    }
}

/// How long history is kept. Raw values match `HistoryRetention` in the app.
enum HistoryKeep: String, CaseIterable, Identifiable, Sendable {
    case oneDay = "1d", sevenDays = "7d", thirtyDays = "30d", forever

    var id: String { rawValue }

    var title: String {
        switch self {
        case .oneDay: return "1 day"
        case .sevenDays: return "7 days"
        case .thirtyDays: return "30 days"
        case .forever: return "Forever"
        }
    }
}

/// The Appearance button in the main window's toolbar: Jott's own windows (main window, setup and their
/// sheets) follow the system or stay light or dark. The floating pill is
/// always dark glass, whatever this or the system says. Raw values are what
/// UserDefaults `window_appearance` stores.
enum JotWindowAppearance: String, CaseIterable, Identifiable, Sendable {
    case system, light, dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    /// Anything missing or unreadable follows the system.
    init(storageValue: String?) {
        self = storageValue.flatMap(JotWindowAppearance.init(rawValue:)) ?? .system
    }

    /// SF Symbol for the toolbar button and its menu.
    var symbol: String {
        switch self {
        case .system: return "display"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }

    /// The order the toolbar menu lists them in.
    static let menuOrder: [JotWindowAppearance] = [.light, .dark, .system]
}

/// Settings > Appearance > Pill position: one of six spots on the screen.
/// Raw values are what UserDefaults `pill_position` stores, the same as the
/// pill's own `FlowPillPosition` (a test keeps them equal). Never rename.
enum JotPillPosition: String, CaseIterable, Identifiable, Sendable {
    case topLeft = "top-left", topCenter = "top-center", topRight = "top-right"
    case bottomLeft = "bottom-left", bottomCenter = "bottom-center", bottomRight = "bottom-right"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .topLeft: return "Top left"
        case .topCenter: return "Top centre"
        case .topRight: return "Top right"
        case .bottomLeft: return "Bottom left"
        case .bottomCenter: return "Bottom centre"
        case .bottomRight: return "Bottom right"
        }
    }

    var isTop: Bool { self == .topLeft || self == .topCenter || self == .topRight }

    /// Anything missing or unreadable is bottom centre.
    init(storageValue: String?) {
        self = storageValue.flatMap(JotPillPosition.init(rawValue:)) ?? .bottomCenter
    }
}

/// A voice macro: when a whole dictation is `command`, Jott types `text`.
struct JotVoiceMacro: Identifiable, Hashable, Sendable {
    var id = UUID()
    var command: String
    var text: String
}

struct MicrophoneDevice: Identifiable, Hashable, Sendable {
    /// How the microphone is connected.
    enum Link: Hashable, Sendable { case builtIn, bluetooth, usb, other }

    let id: String
    let name: String
    var link: Link = .other
}

enum PermissionState: Equatable, Sendable {
    case notDetermined, granted, denied
}

/// What the dictation engine is doing right now. Drives the pill in the
/// "Try it" step and the keycaps.
enum DictationPhase: Equatable, Sendable {
    case idle, listening, processing
}

/// The dictation shortcut as the UI draws it: one keycap per part.
struct DictationShortcut: Equatable, Sendable {
    /// Keycap labels in order, e.g. ["fn"] or ["⌃", "⌥", "Space"].
    var keys: [String]
    /// True when the shortcut is modifier-only (fn, right ⌥ ...) and is held.
    var isHold: Bool = true

    static let fn = DictationShortcut(keys: ["fn"])

    /// "fn", "⌃⌥Space": for sentences like "Hold fn and start talking."
    var spoken: String {
        keys.count == 1 ? keys[0] : keys.joined()
    }
}

enum DictionaryAddResult: Equatable, Sendable {
    case added(String)
    case duplicate(String)
    case empty
}

/// "When Jott hears `heard`, write `written`." Stored as JSON in UserDefaults
/// (`ReplacementStore`); applied by `ReplacementRules.apply`.
struct DictionaryReplacement: Identifiable, Hashable, Codable, Sendable {
    var id: UUID = UUID()
    /// Words or a phrase, matched whole and ignoring case. 1 to 60 characters.
    var heard: String
    /// Put in exactly as typed. 1 to 2,000 characters.
    var written: String
    /// Fire only on `heard` with exactly these capitals ("Min" the name,
    /// never "min" the minute). nil (older entries) and false ignore case.
    var matchCase: Bool? = nil
}

enum ReplacementAddResult: Equatable, Sendable {
    case added(DictionaryReplacement)
    /// Already replaced; carries the existing `heard` as it was typed.
    case duplicate(String)
    case heardTooLong
    case writtenTooLong
    /// Either side is empty (or `heard` has no letters or digits).
    case empty
}

/// The outcome of running the engine again on a kept recording.
enum DictationRetryResult: Equatable, Sendable {
    /// The row now has text.
    case transcribed
    /// Still nothing (or the engine failed again); the row stays as it was.
    case stillNothing
}

/// The pages of the main window, in sidebar order. Settings is a modal over
/// this window (`JotSettingsSection`); the sidebar's Settings row opens it.
enum JotSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case home, dictionary, writing

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "Home"
        case .dictionary: return "Dictionary"
        case .writing: return "Writing"
        }
    }

    var symbol: String {
        switch self {
        case .home: return "house"
        case .dictionary: return "character.book.closed"
        case .writing: return "textformat"
        }
    }
}

/// The sections of the Settings modal, in sidebar order.
enum JotSettingsSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case general, look, microphone, privacy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .look: return "Look"
        case .microphone: return "Microphone"
        case .privacy: return "Privacy & data"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .look: return "paintbrush"
        case .microphone: return "mic"
        case .privacy: return "lock"
        }
    }
}

/// Home's time filter.
enum StatsPeriod: String, CaseIterable, Identifiable, Hashable, Sendable {
    case today, week, all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: return "Today"
        case .week: return "Week"
        case .all: return "All"
        }
    }
}

/// How dictated text is written. Applied after cleanup, by the kind of app
/// it goes into. Every style changes only punctuation and letter case.
enum DictationStyle: String, CaseIterable, Identifiable, Sendable {
    /// Capitals and full punctuation: the text exactly as cleanup made it.
    case formal
    /// Capitals stay; no comma after an opener ("Hey"), no final full stop.
    case casual
    /// Casual, plus no capital at the start of a sentence (except "I",
    /// names, acronyms and Dictionary words).
    case veryCasual

    var id: String { rawValue }
}

/// The kinds of app a style is chosen for, by bundle identifier only.
/// `aiAndCode` (stored as "ai") is AI assistants, code editors and terminals.
enum AppKind: String, CaseIterable, Identifiable, Sendable {
    case personal, work, email
    case aiAndCode = "ai"
    case other

    var id: String { rawValue }
}
