import AppKit
import Foundation
import Observation

// Mock conformers for the preview app. They behave like the real thing closely
// enough to walk every flow: deleting history, adding words, recording a
// shortcut, granting permissions, holding fn to dictate.

@MainActor @Observable
final class MockHistory: HistoryStoring {
    private(set) var entries: [DictationEntry]
    private(set) var screenWords: [DictationEntry.ID: [String]] = [:]

    /// The newest dictation into a chat app gets names "from the screen", as
    /// if this session had read them.
    init(_ entries: [DictationEntry]) {
        self.entries = entries
        let chats: Set<String> = ["com.tinyspeck.slackmacgap", "com.apple.MobileSMS"]
        if let chat = entries.first(where: { chats.contains($0.appBundleID ?? "") && $0.status == .normal }) {
            screenWords[chat.id] = ["Marco", "Priya", "Lisbon"]
        }
    }

    func delete(ids: Set<DictationEntry.ID>) {
        entries.removeAll { ids.contains($0.id) }
    }

    func deleteAll() {
        entries.removeAll()
        screenWords.removeAll()
    }

    func insert(_ entry: DictationEntry) {
        entries.insert(entry, at: 0)
    }

    /// The first attempt on an entry comes back empty (to see "Still nothing
    /// heard"); the second finds words.
    @ObservationIgnored private var attempts: [DictationEntry.ID: Int] = [:]

    func retry(_ id: DictationEntry.ID) async -> DictationRetryResult {
        try? await Task.sleep(for: .seconds(1.4))
        attempts[id, default: 0] += 1
        guard attempts[id] ?? 0 >= 2, let index = entries.firstIndex(where: { $0.id == id }) else { return .stillNothing }
        let old = entries[index]
        let text = JotMockData.retriedSentence
        entries[index] = DictationEntry(id: old.id, date: old.date, text: text, appName: old.appName,
                                        appBundleID: old.appBundleID, audioSeconds: old.audioSeconds,
                                        rawText: text, canRetry: true)
        return .transcribed
    }
}

@MainActor @Observable
final class MockDictionary: DictionaryStoring {
    private(set) var words: [String]
    private(set) var replacements: [DictionaryReplacement]

    init(_ words: [String], replacements: [DictionaryReplacement] = []) {
        self.words = words
        self.replacements = replacements
    }

    func addReplacement(heard: String, written: String, matchCase: Bool) -> ReplacementAddResult {
        let (list, result) = ReplacementRules.adding(heard: heard, written: written, matchCase: matchCase, to: replacements)
        replacements = list
        return result
    }

    func removeReplacement(_ id: DictionaryReplacement.ID) { replacements.removeAll { $0.id == id } }

    func add(_ word: String) -> DictionaryAddResult {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        if let existing = words.first(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return .duplicate(existing)
        }
        words.append(trimmed)
        return .added(trimmed)
    }

    func remove(_ word: String) { words.removeAll { $0 == word } }
}

@MainActor @Observable
final class MockSettings: SettingsStoring {
    private(set) var shortcut: DictationShortcut = .fn
    private(set) var pasteLastShortcut: DictationShortcut?
    private(set) var handsFreeShortcut: DictationShortcut? = DictationShortcut(keys: ["fn", "\u{2318}"], isHold: false)
    var microphones: [MicrophoneDevice] = JotMockData.microphones
    var selectedMicrophoneID: String?
    var systemDefaultMicrophoneName: String? = "MacBook Pro Microphone"
    var soundsEnabled = true
    var openAtLogin = true
    var usesScreenContext = true
    var retention: HistoryKeep = .sevenDays
    var windowAppearance: JotWindowAppearance = .system
    var pillPosition: JotPillPosition = .bottomCenter
    var accentColor: JotAccentChoice {
        get { JotAccentStore.shared.choice }
        set { JotAccentStore.shared.choice = newValue }
    }
    let appVersion = "0.3.0 (Preview)"
    let speechModelCredit = "Speech recognition by OpenAI\u{2019}s Whisper large-v3-turbo, running on this Mac with whisper.cpp by Georgi Gerganov."
    private(set) var isCapturing = false

    func setShortcut(_ new: DictationShortcut) -> String? {
        let modifiers: Set<String> = ["fn", "⌃", "⌥", "⇧", "⌘", "Right ⌥", "Right ⌘"]
        if new.keys.count == 1, !modifiers.contains(new.keys[0]), new.keys[0].count == 1 {
            return "A single letter would type itself. Add a modifier like ⌃ or ⌥."
        }
        shortcut = new
        return nil
    }

    func setPasteLastShortcut(_ new: DictationShortcut) -> String? {
        if new == shortcut { return "That\u{2019}s your dictation key. Try another shortcut." }
        if new.keys.count == 1, new.keys[0].count == 1 {
            return "A single letter would type itself. Add a modifier like \u{2303} or \u{2325}."
        }
        pasteLastShortcut = new
        return nil
    }

    func clearPasteLastShortcut() { pasteLastShortcut = nil }

    private(set) var openShortcut = DictationShortcut(keys: ["\u{2303}", "\u{2325}", "J"], isHold: false)
    func setOpenShortcut(_ new: DictationShortcut) -> String? {
        if new.isHold { return "Use a key with modifiers, like \u{2303}\u{2325}J." }
        if new == shortcut || new == handsFreeShortcut { return "That\u{2019}s already a dictation shortcut. Try another." }
        openShortcut = new
        return nil
    }
    var pressEnterCommand = true
    private(set) var voiceMacros: [JotVoiceMacro] = [JotVoiceMacro(command: "sign off", text: "Talk soon,\nAlex")]

    func addVoiceMacro(command: String, text: String) -> Bool {
        let c = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.isEmpty, !text.isEmpty,
              !voiceMacros.contains(where: { $0.command.caseInsensitiveCompare(c) == .orderedSame }) else { return false }
        voiceMacros.append(JotVoiceMacro(command: c, text: text))
        return true
    }

    func removeVoiceMacro(_ id: JotVoiceMacro.ID) { voiceMacros.removeAll { $0.id == id } }

    func setHandsFreeShortcut(_ new: DictationShortcut) -> String? {
        if new == shortcut { return "The dictation key and the hands-free shortcut must be different." }
        if new == pasteLastShortcut { return "That\u{2019}s your shortcut to paste the last dictation. Try another." }
        handsFreeShortcut = new
        return nil
    }

    func clearHandsFreeShortcut() { handsFreeShortcut = nil }

    /// Preview flag `--paste-last`: start with a shortcut set.
    func presetPasteLast(_ shortcut: DictationShortcut) { pasteLastShortcut = shortcut }

    private var styles: [AppKind: DictationStyle] = [:]
    func style(for kind: AppKind) -> DictationStyle { styles[kind] ?? .formal }
    func setStyle(_ style: DictationStyle, for kind: AppKind) { styles[kind] = style }

    func beginShortcutCapture() { isCapturing = true }
    func endShortcutCapture() { isCapturing = false }
}

@MainActor @Observable
final class MockPermissions: PermissionsProviding {
    private(set) var microphone: PermissionState
    private(set) var accessibility: PermissionState
    /// Seconds after "Open Settings" until the mock grants Accessibility,
    /// standing in for the user flipping the switch.
    var accessibilityGrantDelay: Double = 2.6

    init(microphone: PermissionState, accessibility: PermissionState) {
        self.microphone = microphone
        self.accessibility = accessibility
    }

    func requestMicrophone() {
        guard microphone == .notDetermined else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(650))
            microphone = .granted
        }
    }

    func openMicrophoneSettings() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            microphone = .granted
        }
    }

    func openAccessibilitySettings() {
        // The preview never opens System Settings; it simulates the user granting access.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(accessibilityGrantDelay))
            accessibility = .granted
        }
    }

    func refresh() {}

}

/// Watches the fn key while the preview is frontmost (local monitor, no
/// Accessibility needed) and plays the engine's phases on release.
@MainActor @Observable
final class MockActivity: DictationActivityProviding {
    /// Sample data types nothing; views show `lastTranscript` themselves.
    let typesResults = false
    private(set) var isShortcutPressed = false
    private(set) var phase: DictationPhase = .idle
    private(set) var lastTranscript: String?

    /// Called with each finished mock dictation so Home can show it arrive.
    var onTranscript: ((String) -> Void)?
    /// Recording started (true) or stopped (false), for the mock level.
    @ObservationIgnored var onRecording: ((Bool) -> Void)?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var dictationCount = 0
    @ObservationIgnored private var pressedAt: Date?

    private let followUps = [
        JotMockData.tryItSentence,
        "Remind me to send the invoice to Jordan before Friday.",
        "I think the second option is clearer, let's go with that.",
        "Grabbing lunch, back in twenty.",
    ]

    func startMonitoringFnKey() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let down = event.modifierFlags.contains(.function)
            // Arrow and F-keys also set .function; only react to the bare fn key (keyCode 63).
            if event.keyCode == 63 {
                MainActor.assumeIsolated { self?.setPressed(down) }
            }
            return event
        }
    }

    /// Skip straight to "a dictation happened" (screenshots of the finished Try-it step).
    func completeImmediately(_ text: String) {
        lastTranscript = text
        dictationCount = max(dictationCount, 1)
        phase = .idle
    }

    func setPressed(_ down: Bool) {
        guard down != isShortcutPressed else { return }
        isShortcutPressed = down
        onRecording?(down)
        if down {
            pressedAt = Date()
            phase = .listening
        } else {
            let held = Date().timeIntervalSince(pressedAt ?? Date())
            guard held > 0.25 else { phase = .idle; return }
            phase = .processing
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(700))
                guard phase == .processing else { return }
                let text = followUps[dictationCount % followUps.count]
                dictationCount += 1
                lastTranscript = text
                phase = .idle
                onTranscript?(text)
            }
        }
    }
}

/// Speech-like input level: syllable bursts with natural pauses.
@MainActor @Observable
final class MockInputLevel: InputLevelProviding {
    private(set) var level: Double = 0
    /// When false the mock is silent until `activity` is listening.
    var simulatesSpeech = true
    @ObservationIgnored weak var activity: MockActivity?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var users = 0
    @ObservationIgnored private var t = 0.0

    /// The mock is "recording": the level moves even with no meter open, as
    /// the real adapter reports the recorder's level while a dictation records.
    func recordingChanged(_ recording: Bool) {
        if recording { begin() } else if users == 0 { end() }
    }

    func startMonitoring() {
        users += 1
        begin()
    }

    private func begin() {
        guard task == nil else { return }
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    func stopMonitoring() {
        users = max(0, users - 1)
        guard users == 0, activity?.phase != .listening else { return }
        end()
    }

    private func end() {
        task?.cancel()
        task = nil
        level = 0
    }

    /// Fixed level for screenshots.
    func freeze(at value: Double) {
        task?.cancel()
        task = nil
        level = value
    }

    private func tick() {
        t += 0.033
        let speaking = simulatesSpeech || activity?.phase == .listening
        guard speaking else { level += (0 - level) * 0.3; return }
        // Phrases of ~2.4 s with ~0.9 s pauses; syllables at ~5 Hz inside.
        let phrase = t.truncatingRemainder(dividingBy: 3.3)
        let inPhrase = phrase < 2.4
        let syllable = 0.5 + 0.5 * sin(t * 2 * .pi * 4.6) * sin(t * 2 * .pi * 1.3 + 0.7)
        let jitter = Double.random(in: -0.08...0.08)
        let target = inPhrase ? min(1, 0.25 + 0.6 * abs(syllable) + jitter) : 0.02
        level += (target - level) * (target > level ? 0.55 : 0.25)
    }
}

/// Updates in the preview: `--updates <state>` picks what the row shows.
/// States: none (no update source, no row), off (switch off), up-to-date,
/// ready, development, failed, manual, rolled-back.
@MainActor @Observable
final class MockUpdates: UpdatesProviding {
    let isAvailable: Bool
    var automaticUpdates: Bool
    private let shown: JotUpdateStatus?

    init(state: String) {
        isAvailable = state != "none"
        automaticUpdates = state != "off"
        switch state {
        case "ready": shown = .ready(version: "0.4.0")
        case "development": shown = .development
        case "failed": shown = .couldNotCheck
        case "manual": shown = .manualUpdate
        case "rolled-back": shown = .rolledBack(failed: "0.4.0", current: "0.3.0")
        default: shown = .upToDate
        }
    }

    var status: JotUpdateStatus? { automaticUpdates ? shown : nil }
    private(set) var isChecking = false
    func restartToUpdate() {}
    func openReleasePage() {}

    /// Pretends to check for a moment.
    func checkNow() {
        guard automaticUpdates, !isChecking else { return }
        isChecking = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            isChecking = false
        }
    }
}

/// Polish in the preview: `--polish <state>` picks what the group shows.
/// States: none (no group), off, needs-download (default), downloading,
/// verifying, no-space, failed, memory (a 16 GB Mac on Max), could-not-start,
/// ready. Download plays a short simulated download, then the model is ready.
@MainActor @Observable
final class MockPolish: PolishProviding {
    var mode: JotPolishMode
    let isMaxAvailable: Bool
    private var shown: JotPolishStatus?
    @ObservationIgnored private var task: Task<Void, Never>?

    private static let size = "4.7 GB"
    private static let totalGB = 4.7

    /// nil for `none`: no Polish at all.
    static func make(state: String) -> MockPolish? {
        state == "none" ? nil : MockPolish(state: state)
    }

    init(state: String) {
        mode = state == "off" ? .off : (state == "memory" ? .max : .on)
        isMaxAvailable = state != "memory"
        switch state {
        case "downloading": shown = Self.downloading(0.42)
        case "verifying": shown = .verifying
        case "no-space": shown = .notEnoughSpace(needed: "5.2 GB")
        case "failed": shown = .failed
        case "memory": shown = .needsMoreMemory
        case "could-not-start": shown = .couldNotStart
        case "ready": shown = nil
        default: shown = .needsDownload(size: Self.size)
        }
    }

    var status: JotPolishStatus? { mode == .off ? nil : shown }

    /// Sample answers for the preview's lines (as the model would give them).
    nonisolated(unsafe) static var lineAnswers: [String: String] = [
        "Minna, not Min": #"{"kind":"spell","word":"Minna","misheard":"Min"}"#,
        "very casual with friends": #"{"kind":"style","where":"friends","style":"very casual"}"#,
        "when I say sig type Quinn, tryjott.com": #"{"kind":"replace","say":"sig","type":"Quinn, tryjott.com"}"#,
        "don't use exclamation marks at work": #"{"kind":"unsupported","about":"no exclamation marks at work"}"#,
        "turn the sounds off": #"{"kind":"setting","name":"sounds","on":false}"#,
        "jott not jot": #"{"kind":"spell","word":"Jott","misheard":"jot"}"#,
        "formal in email": #"{"kind":"style","where":"email","style":"formal"}"#,
        "no exclamation marks": #"{"kind":"unsupported","about":"exclamation marks"}"#,
    ]

    static let slowLine = "saturday morning plans"

    var isReadyToRead: Bool { mode != .off && shown == nil }
    func prepareToRead(brief: String) {}

    func readLine(_ line: String, brief: String, started: @escaping @MainActor @Sendable () -> Void) async -> JotLineReading {
        if mode == .off { return .polishOff }
        if shown != nil { return .notDownloaded }
        started()
        // A busy GPU, for the preview's "Reading…" and timed-out rows.
        try? await Task.sleep(for: .milliseconds(line == Self.slowLine ? 10_000 : 250))
        return .reply(Self.lineAnswers[line] ?? #"{"kind":"search"}"#)
    }

    func download() {
        task?.cancel()
        task = Task { @MainActor [weak self] in
            let steps = 60
            for i in 0...steps {
                self?.shown = Self.downloading(Double(i) / Double(steps))
                try? await Task.sleep(for: .milliseconds(100))
                if Task.isCancelled { return }
            }
            self?.shown = .verifying
            try? await Task.sleep(for: .seconds(1.2))
            if Task.isCancelled { return }
            self?.shown = nil
        }
    }

    func cancelDownload() {
        task?.cancel()
        task = nil
        shown = .needsDownload(size: Self.size)
    }

    /// The model is already here after `.couldNotStart`: it starts this time.
    func retry() {
        if shown == .couldNotStart { shown = nil } else { download() }
    }

    private static func downloading(_ fraction: Double) -> JotPolishStatus {
        .downloading(fraction: fraction, done: String(format: "%.1f GB", fraction * totalGB), total: size)
    }
}
