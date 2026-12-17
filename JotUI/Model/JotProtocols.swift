import Foundation
import Observation

// The seams. The UI only ever talks to these protocols; the preview ships
// mocks (JotUI/Mock) and the real app supplies adapters (Sources/JotBridge/JotAdapters.swift).
// Every conformer must be an `@Observable` class so SwiftUI tracks reads made
// through the existential (`any HistoryStoring`).

/// Dictation history, newest first.
@MainActor
protocol HistoryStoring: AnyObject, Observable {
    var entries: [DictationEntry] { get }
    /// Permanently delete. The UI already gave the user a few seconds to undo
    /// before calling this, so it can be immediate and final.
    func delete(ids: Set<DictationEntry.ID>)
    func deleteAll()
    /// Runs the speech engine again on an entry's kept recording (status
    /// `.nothingHeard` or `.failed`, `canRetry` true). On success the entry
    /// gets its text in `entries`; nothing is pasted.
    func retry(_ id: DictationEntry.ID) async -> DictationRetryResult
    /// The names "Use what's on screen" added to Whisper's prompt, by entry,
    /// for dictations made since Jott started. Kept in memory only, never
    /// written to history: an entry from before this launch has none.
    var screenWords: [DictationEntry.ID: [String]] { get }
}

/// Words Jott should always spell right.
@MainActor
protocol DictionaryStoring: AnyObject, Observable {
    /// In the order the user added them (oldest first).
    var words: [String] { get }
    func add(_ word: String) -> DictionaryAddResult
    func remove(_ word: String)

    /// "When Jott hears X, write Y", in the order added (oldest first).
    var replacements: [DictionaryReplacement] { get }
    /// `matchCase`: fire only on `heard` with exactly its capitals.
    func addReplacement(heard: String, written: String, matchCase: Bool) -> ReplacementAddResult
    func removeReplacement(_ id: DictionaryReplacement.ID)
}

@MainActor
protocol SettingsStoring: AnyObject, Observable {
    var shortcut: DictationShortcut { get }
    /// Validate and save a new shortcut. Returns a user-facing error, or nil.
    func setShortcut(_ shortcut: DictationShortcut) -> String?
    /// Pause/resume the global hotkey while the user records a new one.
    func beginShortcutCapture()
    func endShortcutCapture()

    /// "Paste last dictation": types the most recent dictation again. Nil when
    /// no shortcut is set.
    var pasteLastShortcut: DictationShortcut? { get }
    /// Validate and save it (the same checks as the dictation key, and never
    /// equal to the dictation key or the hands-free shortcut). Returns a
    /// user-facing error, or nil.
    func setPasteLastShortcut(_ shortcut: DictationShortcut) -> String?
    func clearPasteLastShortcut()

    /// The hands-free shortcut: press once to start, again to finish. Nil
    /// when it is off. Never equal to the dictation key or "Paste last".
    var handsFreeShortcut: DictationShortcut? { get }
    func setHandsFreeShortcut(_ shortcut: DictationShortcut) -> String?
    func clearHandsFreeShortcut()

    /// Opens the island (default ⌃⌥J; fn J flashes the listening state
    /// before J arrives, so it is offered but not the default).
    var openShortcut: DictationShortcut { get }
    func setOpenShortcut(_ shortcut: DictationShortcut) -> String?
    /// Saying "press enter" at the end of a dictation presses Return (default on).
    var pressEnterCommand: Bool { get set }
    /// Voice macros: say the command alone, get the text.
    var voiceMacros: [JotVoiceMacro] { get }
    /// False when the command is empty or already a macro.
    func addVoiceMacro(command: String, text: String) -> Bool
    func removeVoiceMacro(_ id: JotVoiceMacro.ID)

    var microphones: [MicrophoneDevice] { get }
    /// nil means Automatic (the system default input, or the built-in
    /// microphone when that default is a Bluetooth headset).
    var selectedMicrophoneID: String? { get set }
    /// Name of the microphone Automatic uses right now, shown next to "Automatic".
    var systemDefaultMicrophoneName: String? { get }

    /// The style used for each kind of app (default `.formal` for all).
    /// `StyleRules.example(for:)` renders the example sentence for a style.
    func style(for kind: AppKind) -> DictationStyle
    func setStyle(_ style: DictationStyle, for kind: AppKind)

    var soundsEnabled: Bool { get set }
    var openAtLogin: Bool { get set }
    /// Light, dark or the system's, for Jott's windows only (not the pill).
    var windowAppearance: JotWindowAppearance { get set }
    /// Where the floating pill sits; dragging the pill changes it too.
    var pillPosition: JotPillPosition { get set }
    /// The one accent colour, everywhere at once (window, setup, pill).
    /// Setting it updates `JotAccentStore.shared`, which every view reads.
    var accentColor: JotAccentChoice { get set }
    var retention: HistoryKeep { get set }
    /// "Use what's on screen": read the text around the cursor in the app
    /// being dictated into, for that dictation only (default on).
    var usesScreenContext: Bool { get set }

    var appVersion: String { get }
    /// Credit line for the speech model, shown under Settings' sidebar.
    var speechModelCredit: String { get }
}

@MainActor
protocol PermissionsProviding: AnyObject, Observable {
    var microphone: PermissionState { get }
    var accessibility: PermissionState { get }
    /// Shows the system prompt (or does nothing if already decided).
    func requestMicrophone()
    func openMicrophoneSettings()
    /// Opens System Settings > Privacy & Security > Accessibility.
    func openAccessibilitySettings()
    /// Re-check both permissions. The setup window calls this on a timer
    /// while it waits for Accessibility, so it can advance on its own.
    func refresh()
}

/// Live state of the dictation shortcut and engine.
@MainActor
protocol DictationActivityProviding: AnyObject, Observable {
    /// True while the user physically holds the current shortcut.
    var isShortcutPressed: Bool { get }
    var phase: DictationPhase { get }
    /// The last text Jott produced. The setup "Try it" step shows it.
    var lastTranscript: String? { get }
    /// True when dictation results are typed into the focused field by the
    /// app itself (the real app does, as it does in any other app). Then a
    /// view must never also insert `lastTranscript` into a field: two writers
    /// type the sentence twice. False for sample data, which types nothing.
    var typesResults: Bool { get }
}

/// Microphone input level for meters.
@MainActor
protocol InputLevelProviding: AnyObject, Observable {
    /// 0...1, already smoothed for display.
    var level: Double { get }
    /// Begin metering the selected input: Settings > Microphone's Test (five
    /// seconds or Stop) and setup's microphone step only, never on its own.
    func startMonitoring()
    func stopMonitoring()
}

/// Everything a Jott window needs, handed down through the environment.
@MainActor
@Observable
final class JotServices {
    let history: any HistoryStoring
    let dictionary: any DictionaryStoring
    let settings: any SettingsStoring
    let permissions: any PermissionsProviding
    let activity: any DictationActivityProviding
    let inputLevel: any InputLevelProviding
    /// First word of `NSFullUserName()`; injectable for previews.
    let firstName: String
    /// Clock for "today", greetings and grouping; injectable for previews.
    let now: () -> Date
    /// Opens a URL in the browser (About links). Only called on a click.
    let openURL: (URL) -> Void
    /// Automatic updates; nil where there are none (the preview may pass a mock).
    let updates: (any UpdatesProviding)?
    /// Polish (JotUI/Model/JotPolish.swift); nil hides its Settings group.
    let polish: (any PolishProviding)?
    /// True when Jott was opened straight from the disk image instead of
    /// Applications; setup's first screen then says to move it first.
    let runsFromDiskImage: Bool

    init(history: any HistoryStoring, dictionary: any DictionaryStoring, settings: any SettingsStoring,
         permissions: any PermissionsProviding, activity: any DictationActivityProviding,
         inputLevel: any InputLevelProviding, firstName: String = JotServices.systemFirstName(),
         now: @escaping () -> Date = Date.init, openURL: @escaping (URL) -> Void,
         updates: (any UpdatesProviding)? = nil, polish: (any PolishProviding)? = nil,
         runsFromDiskImage: Bool = false) {
        self.history = history
        self.dictionary = dictionary
        self.settings = settings
        self.permissions = permissions
        self.activity = activity
        self.inputLevel = inputLevel
        self.firstName = firstName
        self.now = now
        self.openURL = openURL
        self.updates = updates
        self.polish = polish
        self.runsFromDiskImage = runsFromDiskImage
    }

    nonisolated static func systemFirstName() -> String {
        let full = NSFullUserName().trimmingCharacters(in: .whitespaces)
        return full.split(separator: " ").first.map(String.init) ?? ""
    }
}
