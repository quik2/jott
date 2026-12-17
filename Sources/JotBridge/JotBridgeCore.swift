import Foundation

// Pure mappings between the app's own types and the Jott window's model types
// (JotUI/Model). No AppKit, no AppState: the test runner compiles this file
// with PipelineHistoryItem, HistoryRetention, ShortcutModels, FlowPillCore,
// WhisperSettings and JotModels.

// MARK: - History

enum JotHistoryMapping {
    /// The text a history row shows: what was pasted, or Whisper's text when
    /// nothing was pasted. Nil for rows with no text (failed runs, silence).
    static func displayText(of item: PipelineHistoryItem) -> String? {
        let cleaned = item.cleanedTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty { return cleaned }
        let raw = item.rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : raw
    }

    /// An empty or failed run is shown (to be retried) only when its
    /// recording was at least this long; shorter ones stay hidden.
    static let retryableMinimumSeconds: Double = 3.0

    /// `audioExists` says whether a kept recording is still on disk (retention
    /// may have deleted it); only then can the row be retried.
    static func entry(from item: PipelineHistoryItem, audioExists: (String) -> Bool = { _ in false }) -> DictationEntry? {
        let canRetry = item.audioFileName.map(audioExists) ?? false
        if !item.isError, let text = displayText(of: item) {
            let raw = item.rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            return DictationEntry(
                id: item.id,
                date: item.timestamp,
                text: text,
                appName: item.targetApp?.name,
                appBundleID: item.targetApp?.bundleIdentifier,
                audioSeconds: item.audioSeconds,
                speechSeconds: item.speechSeconds,
                rawText: raw.isEmpty ? nil : raw,
                canRetry: canRetry
            )
        }
        // No text: "Nothing heard" or "Error: ...". A trailing "press enter"
        // with nothing before it did what was asked, so it is not shown.
        guard !item.status.localizedCaseInsensitiveContains("press enter"),
              let seconds = item.audioSeconds, seconds >= retryableMinimumSeconds else { return nil }
        return DictationEntry(
            id: item.id,
            date: item.timestamp,
            text: "",
            appName: item.targetApp?.name,
            appBundleID: item.targetApp?.bundleIdentifier,
            audioSeconds: seconds,
            words: 0,
            status: item.isError ? .failed : .nothingHeard,
            canRetry: canRetry
        )
    }

    /// Entries for the window, newest first. Failed and empty runs shorter
    /// than `retryableMinimumSeconds` are left out (they stay in the store
    /// until retention removes them).
    static func entries(from items: [PipelineHistoryItem], audioExists: (String) -> Bool = { _ in false }) -> [DictationEntry] {
        items.compactMap { entry(from: $0, audioExists: audioExists) }.sorted { $0.date > $1.date }
    }

    /// Retrying a row that came back empty must be a genuinely different
    /// attempt: the whole recording, without the voice-activity gate. A row
    /// that failed (an error, not silence) is simply run again as it was.
    static func retryUsesVoiceDetection(for status: DictationEntry.Status) -> Bool {
        status != .nothingHeard
    }
}

// MARK: - Retention

enum JotRetentionMapping {
    static func keep(from retention: HistoryRetention) -> HistoryKeep {
        switch retention {
        case .oneDay: return .oneDay
        case .sevenDays: return .sevenDays
        case .thirtyDays: return .thirtyDays
        case .forever: return .forever
        }
    }

    static func retention(from keep: HistoryKeep) -> HistoryRetention {
        switch keep {
        case .oneDay: return .oneDay
        case .sevenDays: return .sevenDays
        case .thirtyDays: return .thirtyDays
        case .forever: return .forever
        }
    }
}

// MARK: - Custom vocabulary (the Dictionary)

/// `AppState.customVocabulary` is one string of terms separated by new lines,
/// commas or semicolons (the same string feeds Whisper's prompt).
enum JotVocabulary {
    static func words(in vocabulary: String) -> [String] {
        vocabulary
            .split(whereSeparator: { $0 == "\n" || $0 == "," || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Adds one word, appended the way "Paste Custom Word to Vocabulary" does.
    /// Returns the new vocabulary string (unchanged unless `.added`).
    static func adding(_ word: String, to vocabulary: String) -> (vocabulary: String, result: DictionaryAddResult) {
        // A pasted "a, b" would become two terms; keep a word a word.
        let trimmed = word
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: ",", with: " ")
            .replacingOccurrences(of: ";", with: " ")
            .split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")
        guard !trimmed.isEmpty else { return (vocabulary, .empty) }
        if let existing = words(in: vocabulary).first(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return (vocabulary, .duplicate(existing))
        }
        var current = vocabulary.trimmingCharacters(in: .whitespacesAndNewlines)
        if current.isEmpty {
            current = trimmed
        } else {
            if !current.hasSuffix(",") { current += "," }
            current += "\n\(trimmed)"
        }
        return (current, .added(trimmed))
    }

    /// Removes every exact occurrence of `word`; the rest is written back
    /// joined by ", ".
    static func removing(_ word: String, from vocabulary: String) -> String {
        words(in: vocabulary).filter { $0 != word }.joined(separator: ", ")
    }
}

// MARK: - Shortcut

/// Converts between the app's `ShortcutBinding` and the keycap labels the Jott
/// window draws and records (`fn`, `⌃ ⌥ ⇧ ⌘`, `Right ⌥`, `Right ⌘`, plus a key
/// name such as `Space`, `F5` or `A`).
enum JotShortcutConversion {
    enum ConversionError: Error, Equatable {
        case message(String)
        var text: String { if case .message(let m) = self { return m }; return "" }
    }

    /// Modifier labels in the order the recorder writes them.
    private static let modifierOrder: [(label: String, keyCode: UInt16)] = [
        ("fn", 63), ("⌃", 59), ("Right ⌃", 62), ("⌥", 58), ("Right ⌥", 61),
        ("⇧", 56), ("Right ⇧", 60), ("⌘", 55), ("Right ⌘", 54),
    ]

    static func modifierKeyCode(forLabel label: String) -> UInt16? {
        modifierOrder.first { $0.label == label }?.keyCode
    }

    static func label(forModifierKeyCode keyCode: UInt16) -> String? {
        modifierOrder.first { $0.keyCode == keyCode }?.label
    }

    private static let namedKeys: [String: UInt16] = [
        "Space": 49, "Return": 36, "Tab": 48, "Delete": 51,
        "F1": 122, "F2": 120, "F3": 99, "F4": 118, "F5": 96, "F6": 97, "F7": 98, "F8": 100,
        "F9": 101, "F10": 109, "F11": 103, "F12": 111, "F13": 105, "F14": 107, "F15": 113,
        "F16": 106, "F17": 64, "F18": 79, "F19": 80, "F20": 90,
    ]

    /// US (ANSI) positions, used when the current keyboard layout cannot say.
    private static let usKeyCodes: [Character: UInt16] = [
        "A": 0, "S": 1, "D": 2, "F": 3, "H": 4, "G": 5, "Z": 6, "X": 7, "C": 8, "V": 9,
        "B": 11, "Q": 12, "W": 13, "E": 14, "R": 15, "Y": 16, "T": 17, "1": 18, "2": 19,
        "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28,
        "0": 29, "]": 30, "O": 31, "U": 32, "[": 33, "I": 34, "P": 35, "L": 37, "J": 38,
        "'": 39, "K": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "N": 45, "M": 46, ".": 47,
        "`": 50,
    ]

    private static func isFunctionKey(_ keyCode: UInt16) -> Bool {
        namedKeys.contains { $0.key.hasPrefix("F") && $0.value == keyCode }
    }

    // MARK: Binding -> keycaps

    static func shortcut(from binding: ShortcutBinding) -> DictationShortcut {
        switch binding.kind {
        case .disabled:
            return DictationShortcut(keys: ["Off"], isHold: false)
        case .modifierKey:
            var codes = modifierKeyCodes(of: binding)
            codes.insert(binding.keyCode)
            return DictationShortcut(keys: orderedLabels(codes), isHold: true)
        case .key:
            let keyName: String
            if let named = namedKeys.first(where: { $0.value == binding.keyCode })?.key {
                keyName = named
            } else {
                keyName = binding.keyDisplay
            }
            return DictationShortcut(keys: orderedLabels(modifierKeyCodes(of: binding)) + [keyName], isHold: false)
        }
    }

    /// Modifier keys other than the primary one, side-specific when the binding
    /// is (Right ⌥), generic (left-side code) otherwise.
    private static func modifierKeyCodes(of binding: ShortcutBinding) -> Set<UInt16> {
        var codes: Set<UInt16> = []
        let exact = (binding.exactModifierKeyCodes ?? []).subtracting(binding.kind == .modifierKey ? [binding.keyCode] : [])
        let pairs: [(ShortcutModifiers, left: UInt16, right: UInt16?)] = [
            (.function, 63, nil), (.control, 59, 62), (.option, 58, 61), (.shift, 56, 60), (.command, 55, 54),
        ]
        for (modifier, left, right) in pairs {
            let hasLeft = exact.contains(left)
            let hasRight = right.map(exact.contains) ?? false
            if hasRight && !hasLeft, let right {
                codes.insert(right)
            } else if hasLeft || binding.modifiers.contains(modifier) {
                if !(binding.kind == .modifierKey && ShortcutBinding.logicalModifier(forKeyCode: binding.keyCode) == modifier) {
                    codes.insert(left)
                }
            }
        }
        return codes
    }

    private static func orderedLabels(_ codes: Set<UInt16>) -> [String] {
        modifierOrder.filter { codes.contains($0.keyCode) }.map(\.label)
    }

    // MARK: Keycaps -> binding

    /// Builds the binding the recorder's keycaps describe, or a user-facing
    /// reason it cannot be used. `keyCodeForCharacter` maps a typed character
    /// to its key on the current keyboard layout (nil falls back to US).
    static func binding(
        from shortcut: DictationShortcut,
        keyCodeForCharacter: (String) -> UInt16? = { _ in nil }
    ) -> Result<ShortcutBinding, ConversionError> {
        let keys = shortcut.keys
        guard !keys.isEmpty else { return .failure(.message("Press the keys you want to use.")) }

        let modifierLabels = keys.filter { modifierKeyCode(forLabel: $0) != nil }
        let others = keys.filter { modifierKeyCode(forLabel: $0) == nil }

        if others.isEmpty {
            // Modifier only: held, like fn or Right ⌥.
            guard modifierLabels.count == 1, let code = modifierKeyCode(forLabel: modifierLabels[0]) else {
                return .failure(.message("Use one key on its own, like fn or Right ⌥, or add a regular key."))
            }
            switch code {
            case 63: return .success(ShortcutPreset.fnKey.binding)
            case 61: return .success(ShortcutPreset.rightOption.binding)
            case 54, 62, 60:
                return .success(ShortcutBinding(
                    keyCode: code,
                    keyDisplay: ShortcutBinding.exactModifierDisplayLabel(for: code) ?? "Modifier",
                    modifiers: [],
                    kind: .modifierKey,
                    preset: nil,
                    exactModifierKeyCodes: [code]
                ))
            default:
                return .failure(.message("\(modifierLabels[0]) on its own is part of too many other shortcuts. Try fn or Right ⌥."))
            }
        }

        guard others.count == 1, let keyName = others.last else {
            return .failure(.message("Use one regular key with any modifiers."))
        }

        let keyCode: UInt16
        if let named = namedKeys[keyName] {
            keyCode = named
        } else if keyName.count == 1, let fromLayout = keyCodeForCharacter(keyName) {
            keyCode = fromLayout
        } else if keyName.count == 1, let character = keyName.uppercased().first, let us = usKeyCodes[character] {
            keyCode = us
        } else {
            return .failure(.message("That key can\u{2019}t be used for dictation. Try another."))
        }
        if keyCode == 53 {
            return .failure(.message("Esc stops dictation, so it can\u{2019}t start it. Try another key."))
        }

        let modifierCodes = Set(modifierLabels.compactMap(modifierKeyCode(forLabel:)))
        if modifierCodes.isEmpty && !isFunctionKey(keyCode) {
            if keyName.count == 1, keyName.first?.isLetter == true {
                return .failure(.message("A single letter would type itself. Add a modifier like ⌃ or ⌥."))
            }
            return .failure(.message("\(keyName) on its own is needed for typing. Add a modifier like ⌃ or ⌥."))
        }

        if keyCode == 96 && modifierCodes.isEmpty { return .success(ShortcutPreset.f5.binding) }
        // "⌘" means either Command key; "Right ⌘" means that one only. No
        // other modifier may be held (exact match, as the old recorder did).
        var exact: Set<UInt16> = []
        for code in modifierCodes {
            let isSideSpecific = modifierLabels.contains { $0.hasPrefix("Right ") && modifierKeyCode(forLabel: $0) == code }
            if isSideSpecific {
                exact.insert(code)
            } else if let modifier = ShortcutBinding.logicalModifier(forKeyCode: code) {
                exact.formUnion(ShortcutBinding.exactModifierKeyCodesPreservingSides(for: modifier))
            }
        }
        return .success(ShortcutBinding(
            keyCode: keyCode,
            keyDisplay: namedKeys[keyName] != nil ? keyName : keyName.uppercased(),
            modifiers: ShortcutBinding.modifiers(for: modifierCodes),
            kind: .key,
            preset: nil,
            exactModifierKeyCodes: ShortcutBinding.normalizedExactModifierKeyCodes(exact)
        ))
    }
}

// MARK: - Shortcut conflicts, in the window's words

/// Settings' two shortcut rows: the dictation key (hold) and "Paste last
/// dictation" (the app's Paste Again, `copyAgain`). AppState's `setShortcut`
/// still checks the same conflicts; these give the window's wording first.
enum JotShortcutConflict {
    static let pasteLastIsDictationKey = "That\u{2019}s your dictation key. Try another shortcut."
    static let pasteLastIsHandsFree = "Jott uses that to start hands-free dictation. Try another shortcut."
    static let dictationKeyIsPasteLast = "That\u{2019}s your shortcut to paste the last dictation. Try another."
    static let isOpenJott = "That\u{2019}s your shortcut to open Jott. Try another."
    static let openJottIsDictation = "That\u{2019}s already a dictation shortcut. Try another."
    static let openJottNeedsAKey = "Use a key with modifiers, like \u{2303}\u{2325}J."

    static func pasteLast(_ binding: ShortcutBinding, hold: ShortcutBinding, toggle: ShortcutBinding) -> String? {
        if binding.conflicts(with: hold) { return pasteLastIsDictationKey }
        if binding.conflicts(with: toggle) { return pasteLastIsHandsFree }
        return nil
    }

    static func dictationKey(_ binding: ShortcutBinding, pasteLast: ShortcutBinding) -> String? {
        binding.conflicts(with: pasteLast) ? dictationKeyIsPasteLast : nil
    }

    /// The keycaps for "Paste last dictation", or nil when it is off.
    static func pasteLastKeys(_ binding: ShortcutBinding) -> DictationShortcut? {
        binding.isDisabled ? nil : JotShortcutConversion.shortcut(from: binding)
    }
}

// MARK: - Speech engine state for the pill

extension FlowPillEngineStatus {
    init(_ state: WhisperEngineState) {
        switch state {
        case .loading: self = .loading
        case .ready: self = .ready
        case .failed(let message): self = .failed(message)
        }
    }
}

// MARK: - About

/// What the level meter's microphone tap should do right now. One rule, asked
/// again whenever anything changes, so the meter cannot be left switched off
/// by a missed event (it used to restart once, 0.4 s after a recording, and
/// stay dead if that single attempt came too early).
enum JotLevelMeterPlan {
    enum Action: Equatable { case start, stop, none }

    /// - wanted: a microphone test (Settings) or setup's microphone step is running.
    /// - recorderBusy: a dictation has, is about to take, or has just released the microphone.
    static func action(wanted: Bool, recorderBusy: Bool, authorized: Bool, running: Bool) -> Action {
        let shouldRun = wanted && authorized && !recorderBusy
        if shouldRun && !running { return .start }
        if !shouldRun && running { return .stop }
        return .none
    }

    /// Wanted but not running: keep checking until it can run.
    static func shouldKeepChecking(wanted: Bool, running: Bool) -> Bool { wanted && !running }
}

enum JotCredits {
    /// "1.0.0 (3)", or just "1.0.0" when the build number says the same.
    static func versionString(short: String, build: String) -> String {
        if short.isEmpty { return build }
        if build.isEmpty || build == short { return short }
        return "\(short) (\(build))"
    }

    /// The Whisper model name in a ggml file name:
    /// "ggml-large-v3-turbo-q8_0.bin" -> "large-v3-turbo".
    static func modelName(fromFileName fileName: String?) -> String? {
        guard var name = fileName?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
        if name.hasSuffix(".bin") { name.removeLast(4) }
        if name.hasPrefix("ggml-") { name.removeFirst(5) }
        // Drop a quantization suffix such as -q8_0 or -q5_1.
        if let range = name.range(of: #"-q\d+(_\d+|_k)?$"#, options: .regularExpression) {
            name.removeSubrange(range)
        }
        return name.isEmpty ? nil : name
    }

    /// One line for About: the exact model and runtime the app ships.
    static func speechModelCredit(modelFileName: String?) -> String {
        let model = modelName(fromFileName: modelFileName).map { "Whisper \($0)" } ?? "Whisper"
        return "Speech recognition by OpenAI\u{2019}s \(model), running on this Mac with whisper.cpp by Georgi Gerganov."
    }
}

/// The one line under the Polish setting (Settings > Polish), from the
/// controller's state. Pure, so each case is tested.
enum JotPolishMapping {
    struct State: Equatable {
        var mode: PolishMode
        var isMaxAvailable: Bool
        var totalBytes: Int64
        var installed: Bool
        var downloading: Bool
        var download: PolishModelStatus?
        var spaceNeeded: Int64?
        var engineFailed: Bool
    }

    static func status(_ s: State) -> JotPolishStatus? {
        if s.mode == .off { return nil }
        if s.mode == .max, !s.isMaxAvailable { return .needsMoreMemory }
        if s.downloading || s.download?.isRunning == true && s.download?.isStale() == false {
            if s.download?.state == .verifying { return .verifying }
            let done = s.download?.bytesDone ?? 0
            let total = s.download?.bytesTotal ?? s.totalBytes
            return .downloading(fraction: s.download?.fraction ?? 0,
                                done: PolishSettings.size(done), total: PolishSettings.size(total))
        }
        if s.installed { return s.engineFailed ? .couldNotStart : nil }
        if let needed = s.spaceNeeded ?? (s.download?.reason == .notEnoughSpace ? s.download?.bytesNeeded : nil) {
            return .notEnoughSpace(needed: PolishSettings.size(needed))
        }
        if s.download?.state == .failed { return .failed }
        return .needsDownload(size: PolishSettings.size(s.totalBytes))
    }

    static func mode(_ mode: PolishMode) -> JotPolishMode {
        switch mode {
        case .off: return .off
        case .on: return .on
        case .max: return .max
        }
    }

    static func mode(_ mode: JotPolishMode) -> PolishMode {
        switch mode {
        case .off: return .off
        case .on: return .on
        case .max: return .max
        }
    }
}

// MARK: - Where Jott runs from

enum JotInstallLocation {
    /// True for a copy opened straight from the disk image: on a read-only
    /// volume, or moved by macOS into App Translocation (what Gatekeeper
    /// does to a downloaded app opened where it was downloaded). Such a
    /// copy goes away when the image is ejected, with its permissions. A
    /// copy kept on a writable external drive is left alone.
    static func runsFromDiskImage(bundlePath: String, volumeIsReadOnly: Bool) -> Bool {
        volumeIsReadOnly || bundlePath.contains("/AppTranslocation/")
    }
}
