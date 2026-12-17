import Foundation
import Combine
import AppKit
import AVFoundation
import CoreAudio
import ServiceManagement
import ApplicationServices
import Carbon
import os.log
private let recordingLog = OSLog(subsystem: AppName.bundleIdentifier, category: "Recording")

struct VoiceMacro: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var command: String
    var payload: String
}

struct PrecomputedMacro {
    let original: VoiceMacro
    let normalizedCommand: String
}


private struct PreservedPasteboardEntry {
    let type: NSPasteboard.PasteboardType
    let value: Value

    enum Value {
        case string(String)
        case propertyList(Any)
        case data(Data)
    }
}

private struct PreservedPasteboardItem {
    let entries: [PreservedPasteboardEntry]

    init(item: NSPasteboardItem) {
        self.entries = item.types.compactMap { type in
            if let string = item.string(forType: type) {
                return PreservedPasteboardEntry(type: type, value: .string(string))
            }
            if let propertyList = item.propertyList(forType: type) {
                return PreservedPasteboardEntry(type: type, value: .propertyList(propertyList))
            }
            if let data = item.data(forType: type) {
                return PreservedPasteboardEntry(type: type, value: .data(data))
            }
            return nil
        }
    }

    func makePasteboardItem() -> NSPasteboardItem {
        let item = NSPasteboardItem()
        for entry in entries {
            switch entry.value {
            case .string(let string):
                item.setString(string, forType: entry.type)
            case .propertyList(let propertyList):
                item.setPropertyList(propertyList, forType: entry.type)
            case .data(let data):
                item.setData(data, forType: entry.type)
            }
        }
        return item
    }
}

private struct PreservedPasteboardSnapshot {
    let items: [PreservedPasteboardItem]

    init(pasteboard: NSPasteboard) {
        self.items = (pasteboard.pasteboardItems ?? []).map(PreservedPasteboardItem.init)
    }

    func restore(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        _ = pasteboard.writeObjects(items.map { $0.makePasteboardItem() })
    }
}

/// A dictation's text on its way into the frontmost app.
private struct TextDelivery {
    let text: String
    /// The rule-cleaned text when Polish changed it, for "Get my words back"
    /// (`UndoRecovery`); nil otherwise.
    var ruleText: String? = nil
    /// The app it goes to, for how it is shaped (`PreparedPaste`).
    let bundleIdentifier: String?
    /// Words whose capital stays when the text lands mid-sentence: the
    /// Dictionary's and the names on screen (`PasteJoin`).
    var keptWords: Set<String> = []
    let pressEnter: Bool
    /// The row to add the paste time to (nil for "paste last dictation").
    let historyEntry: PipelineHistoryItem?
    /// The app it may be typed into (`PasteDelivery.decide`); nil: any.
    let targetProcess: Int32?
    let timings: DictationTimings?
    let microphoneDisconnected: Bool
}

/// What a finished dictation hands the delivery queue.
private enum DeliveryItem {
    case text(TextDelivery)
    /// "press enter" on its own, only into the app it was for.
    case pressEnter(targetProcess: Int32?)
    /// An error or other outcome to show on the pill.
    case notice(String)
    case nothing
}

private struct TranscriptCommandParsingResult {
    let transcript: String
    let shouldPressEnterAfterPaste: Bool
}

final class AppState: ObservableObject, @unchecked Sendable {
    private enum ActiveAudioInterruption {
        case muted(previouslyMuted: Bool)
    }

    private let holdShortcutStorageKey = "hold_shortcut"
    private let toggleShortcutStorageKey = "toggle_shortcut"
    private let copyAgainShortcutStorageKey = "copy_again_shortcut"
    private let savedHoldCustomShortcutStorageKey = "saved_hold_custom_shortcut"
    private let savedToggleCustomShortcutStorageKey = "saved_toggle_custom_shortcut"
    private let savedCopyAgainCustomShortcutStorageKey = "saved_copy_again_custom_shortcut"
    /// "Open Jott" (the island). New with the island; default ⌃⌥J.
    private static let openIslandShortcutStorageKey = "open_island_shortcut"
    private let customVocabularyStorageKey = "custom_vocabulary"
    private let selectedMicrophoneStorageKey = "selected_microphone_id"
    private let shortcutStartDelayStorageKey = "shortcut_start_delay"
    private let preserveClipboardStorageKey = "preserve_clipboard"
    private let keepDictationInClipboardHistoryStorageKey = "keep_dictation_in_clipboard_history"
    private let pressEnterVoiceCommandStorageKey = "press_enter_voice_command_enabled"
    private let alertSoundsEnabledStorageKey = "alert_sounds_enabled"
    private let soundVolumeStorageKey = "sound_volume"
    private let voiceMacrosStorageKey = "voice_macros"
    private let dictationAudioInterruptionEnabledStorageKey = "dictation_audio_interruption_enabled"
    private let pasteAfterShortcutReleaseDelay: TimeInterval = 0.03
    private let pressEnterAfterPasteDelay: TimeInterval = 0.2
    /// One wait for both: after Jott's ⌘V, before the clipboard is touched
    /// again (the next item of a burst, or putting the user's clipboard
    /// back). Apps read the clipboard when they handle the ⌘V, and some
    /// (Electron apps, busy browsers) do that late; 1 s is the delay that
    /// restoring the clipboard has always used for that reason.
    private let clipboardSettleDelay: TimeInterval = 1.0
    /// A safety bound on history rows, far above what a week of dictation
    /// makes; `historyRetention` is what normally removes rows. Recordings
    /// are kept only for the newest rows (`HistoryAudioPolicy`).
    let maxPipelineHistoryCount = 5000
    private static let trailingPressEnterCommandPattern = try! NSRegularExpression(
        pattern: #"(?i)(?:^|[ \t\r\n,;:\-]+)press[ \t\r\n]+enter[\s\p{P}]*$"#
    )

    @Published var hasCompletedSetup: Bool {
        didSet {
            UserDefaults.standard.set(hasCompletedSetup, forKey: "hasCompletedSetup")
        }
    }

    @Published var holdShortcut: ShortcutBinding {
        didSet {
            persistShortcut(holdShortcut, key: holdShortcutStorageKey)
            restartHotkeyMonitoring()
        }
    }

    @Published var toggleShortcut: ShortcutBinding {
        didSet {
            persistShortcut(toggleShortcut, key: toggleShortcutStorageKey)
            restartHotkeyMonitoring()
        }
    }

    @Published var copyAgainShortcut: ShortcutBinding {
        didSet {
            persistShortcut(copyAgainShortcut, key: copyAgainShortcutStorageKey)
            restartHotkeyMonitoring()
        }
    }

    /// Opens and closes the island. Never equal to the other shortcuts.
    @Published var openIslandShortcut: ShortcutBinding = AppState.loadOpenIslandShortcut() {
        didSet {
            persistShortcut(openIslandShortcut, key: Self.openIslandShortcutStorageKey)
            restartHotkeyMonitoring()
        }
    }

    private static func loadOpenIslandShortcut() -> ShortcutBinding {
        guard let data = UserDefaults.standard.data(forKey: openIslandShortcutStorageKey),
              let decoded = try? JSONDecoder().decode(ShortcutBinding.self, from: data) else { return .defaultOpenIsland }
        return decoded.normalizedForStorageMigration()
    }

    @Published private(set) var savedHoldCustomShortcut: ShortcutBinding? {
        didSet {
            persistOptionalShortcut(savedHoldCustomShortcut, key: savedHoldCustomShortcutStorageKey)
        }
    }

    @Published private(set) var savedToggleCustomShortcut: ShortcutBinding? {
        didSet {
            persistOptionalShortcut(savedToggleCustomShortcut, key: savedToggleCustomShortcutStorageKey)
        }
    }

    @Published private(set) var savedCopyAgainCustomShortcut: ShortcutBinding? {
        didSet {
            persistOptionalShortcut(savedCopyAgainCustomShortcut, key: savedCopyAgainCustomShortcutStorageKey)
        }
    }

    @Published var customVocabulary: String {
        didSet {
            UserDefaults.standard.set(customVocabulary, forKey: customVocabularyStorageKey)
            // Polish's instructions list the Dictionary's words: process them again now.
            if customVocabulary != oldValue { keepPolishReady() }
        }
    }

    @Published var shortcutStartDelay: TimeInterval {
        didSet {
            UserDefaults.standard.set(shortcutStartDelay, forKey: shortcutStartDelayStorageKey)
        }
    }

    @Published var dictationAudioInterruptionEnabled: Bool {
        didSet {
            UserDefaults.standard.set(
                dictationAudioInterruptionEnabled,
                forKey: dictationAudioInterruptionEnabledStorageKey
            )
        }
    }

    @Published var preserveClipboard: Bool {
        didSet {
            UserDefaults.standard.set(preserveClipboard, forKey: preserveClipboardStorageKey)
        }
    }

    @Published var keepDictationInClipboardHistory: Bool {
        didSet {
            UserDefaults.standard.set(keepDictationInClipboardHistory, forKey: keepDictationInClipboardHistoryStorageKey)
        }
    }

    @Published var isPressEnterVoiceCommandEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isPressEnterVoiceCommandEnabled, forKey: pressEnterVoiceCommandStorageKey)
        }
    }

    @Published var alertSoundsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(alertSoundsEnabled, forKey: alertSoundsEnabledStorageKey)
        }
    }

    @Published var soundVolume: Float {
        didSet {
            UserDefaults.standard.set(soundVolume, forKey: soundVolumeStorageKey)
        }
    }

    private var precomputedMacros: [PrecomputedMacro] = []

    @Published var voiceMacros: [VoiceMacro] = [] {
        didSet {
            if let data = try? JSONEncoder().encode(voiceMacros) {
                UserDefaults.standard.set(data, forKey: voiceMacrosStorageKey)
            }
            precomputeMacros()
        }
    }

    @Published var isRecording = false {
        didSet {
            guard oldValue != isRecording else { return }
            AppState.writeRecordingStateFlag(isRecording)
        }
    }
    @Published var isTranscribing = false
    @Published var retryingItemIDs: Set<UUID> = []
    @Published var lastTranscript: String = ""
    /// After ⌘Z takes back a polished paste, "Paste last dictation" types
    /// the rule-cleaned text instead (main thread only).
    private var undoRecovery = UndoRecovery()
    /// The island had a Jott field with the cursor when this recording
    /// started: its words go into that field, raw (no Polish, no history).
    private var islandActivationObserver: NSObjectProtocol?
    @Published var errorMessage: String?
    @Published var statusText: String = "Ready"
    @Published var hasAccessibility = false
    @Published var hotkeyMonitoringErrorMessage: String?
    /// Whether the speech model is loading, ready or failed (mirrors
    /// `LocalWhisperEngine.shared.state`, on the main thread).
    @Published private(set) var speechEngineState: WhisperEngineState = .loading
    /// True while the hold-to-talk shortcut is physically held (from the
    /// global shortcut monitor). Drives the keycaps in the Jott window.
    @Published private(set) var isHoldShortcutPressed = false
    /// Called on the main thread just before the recorder opens the
    /// microphone, so the window's level meter can let go of the device first.
    var onRecordingWillStart: (() -> Void)?
    @Published var pipelineHistory: [PipelineHistoryItem] = []
    /// History's "From screen" line: the names "Use what's on screen" added to
    /// Whisper's prompt, by history row, for dictations since Jott started.
    /// In memory only: never written to history, logs or disk, and gone when
    /// Jott quits (docs/DESIGN.md, "What's on screen").
    @Published private(set) var sessionScreenWords: [UUID: [String]] = [:]
    @Published var historyRetention: HistoryRetention {
        didSet {
            historyRetention.save(to: .standard)
            applyHistoryRetention()
        }
    }
    @Published var launchAtLogin: Bool {
        didSet { setLaunchAtLogin(launchAtLogin) }
    }

    @Published var selectedMicrophoneID: String {
        didSet {
            UserDefaults.standard.set(selectedMicrophoneID, forKey: selectedMicrophoneStorageKey)
        }
    }
    @Published var availableMicrophones: [AudioDevice] = []
    /// The style for each kind of app (`AppKindTable`); `.formal` everywhere
    /// until the user chooses.
    @Published var dictationStyles: [AppKind: DictationStyle] = DictationStyleStore.load(from: .standard) {
        didSet { DictationStyleStore.save(dictationStyles, to: .standard) }
    }
    /// The Dictionary's replacements ("when Jott hears X, write Y"), oldest
    /// first; UserDefaults `dictionary_replacements` (`ReplacementStore`).
    @Published var replacements: [DictionaryReplacement] = ReplacementStore.load(from: .standard) {
        didSet { ReplacementStore.save(replacements, to: .standard) }
    }
    /// Undo after cancel: the cancelled recording kept for a few seconds.
    private var cancelledDictation = CancelledDictationUndo()
    /// "Hold fn and think out loud": when a tap of the hold key gets the hint.
    private let holdHintPolicy = HoldHintPolicy(store: UserDefaultsHoldHintStore())
    /// When the hold shortcut went down (system uptime), to tell a tap from a hold.
    private var holdPressedAt: TimeInterval?

    let audioRecorder = AudioRecorder()
    let hotkeyManager = HotkeyManager()
    let overlayManager = RecordingOverlayManager()
    private var accessibilityTimer: Timer?
    private var audioLevelCancellable: AnyCancellable?
    private var overlaySettingsCancellables: [AnyCancellable] = []
    private var recordingInitializationTimer: DispatchSourceTimer?
    /// Each dictation in flight's transcription, and its saved recording.
    private var transcriptionTasks: [UInt64: Task<Void, Never>] = [:]
    private var transcribingAudioFileNames: [UInt64: String] = [:]
    /// The dictations in flight: they own `isTranscribing`, `transcriptionTasks` and the
    /// pill; see `DictationOwnership`.
    private var dictationOwnership = DictationOwnership()
    /// The app the current recording is typed into, captured when recording
    /// starts. Handed to the dictation (and cleared) when recording stops, so
    /// each dictation carries its own; cleared when a recording is cancelled.
    private var recordingTargetApp: DictationTargetApp?
    /// "Use what's on screen": the read of that app started with the
    /// recording. Handed to the dictation and cleared with
    /// `recordingTargetApp`; the context it holds lives only as long as that
    /// one dictation and is never stored.
    private var recordingScreenCapture: ScreenContextReader.Capture?
    /// Bumped by "Delete All History", so a run still transcribing when the
    /// history was deleted is not written afterwards.
    private var historyClearGeneration = 0
    private var speechEngineCancellable: AnyCancellable?
    private var terminationObserver: NSObjectProtocol?
    private var audioDeviceObservers: [NSObjectProtocol] = []
    /// Listens for the system default input changing (no connect or
    /// disconnect happens then), so Automatic is re-decided.
    private var defaultInputListener: AudioObjectPropertyListenerBlock?
    private var needsMicrophoneRefreshAfterRecording = false
    private let pipelineHistoryStore = PipelineHistoryStore()
    #if JOT_ACCEPTANCE
    /// Acceptance build only: `count` synthetic rows spread over the last six days.
    func acceptanceSeedHistory(count: Int) {
        let now = Date()
        let items = (0..<count).map { i in
            PipelineHistoryItem(
                timestamp: now.addingTimeInterval(-Double(i + 60) * (6 * 86_400 / Double(max(count, 1)))),
                rawTranscript: "Synthetic row number \(i) for the history timing test.",
                cleanedTranscript: "Synthetic row number \(i) for the history timing test.",
                status: "Transcribed and cleaned up",
                timings: "audio 3.20 s · speech 2.90 s · model wait 0.0 ms · decode 1.0 ms · whisper 300 ms · rules 0.4 ms",
                customVocabulary: "",
                targetApp: DictationTargetApp(name: "Acceptance", bundleIdentifier: AppName.bundleIdentifier + ".acceptance-target"))
        }
        pipelineHistoryStore.acceptanceInsert(items)
        pipelineHistory = pipelineHistoryStore.loadAllHistory()
    }
    #endif
    private let shortcutSessionController = DictationShortcutSessionController()
    /// The shortcut session the current recording (or pending start) belongs
    /// to; deferred work for an older session leaves it alone.
    private var recordingSession: UInt64?
    /// Results go out one at a time, in the order the dictations stopped.
    private var deliveryQueue = DictationDeliveryQueue<DeliveryItem>()
    /// Ids for "paste last dictation", which joins the same line.
    private var nextPasteLastID: UInt64 = 1 << 62
    /// The user's clipboard while a burst of deliveries is going out (taken
    /// before the first, put back after the last), and what Jott last wrote.
    private var clipboardPlan: ClipboardPlan<PreservedPasteboardSnapshot?>?
    /// The app each dictation in flight may be typed into: the one in front
    /// when its recording stopped (Undo: when Undo was clicked).
    private var dictationTargetProcess: [UInt64: Int32] = [:]
    /// Outcomes to show on the pill once it is free (errors, "Copied...").
    private var pendingNotices: [String] = []
    /// A cancelled hands-free recording is being finished; its Undo is not decided yet.
    private var awaitingCancelledRecording = false
    private var activeRecordingTriggerMode: RecordingTriggerMode?
    private var pendingShortcutStartTask: Task<Void, Never>?
    private var pendingShortcutStartMode: RecordingTriggerMode?
    private var automaticTerminationDisabled = false
    private var activeAudioInterruption: ActiveAudioInterruption?
    private var shouldMonitorHotkeys = false
    private var isCapturingShortcut = false
    private var isAwaitingMicrophonePermission = false
    private var pendingMicrophonePermissionTriggerMode: RecordingTriggerMode?
    private var historyRetentionTimer: Timer?

    init() {
        let hasCompletedSetup = UserDefaults.standard.bool(forKey: "hasCompletedSetup")
        let shortcuts = Self.loadShortcutConfiguration(
            holdKey: holdShortcutStorageKey,
            toggleKey: toggleShortcutStorageKey,
            copyAgainKey: copyAgainShortcutStorageKey
        )
        let savedHoldCustomShortcut = Self.loadSavedCustomShortcut(
            forKey: savedHoldCustomShortcutStorageKey,
            fallback: shortcuts.hold.isCustom ? shortcuts.hold : nil
        )
        let savedToggleCustomShortcut = Self.loadSavedCustomShortcut(
            forKey: savedToggleCustomShortcutStorageKey,
            fallback: shortcuts.toggle.isCustom ? shortcuts.toggle : nil
        )
        let savedCopyAgainCustomShortcut = Self.loadSavedCustomShortcut(
            forKey: savedCopyAgainCustomShortcutStorageKey,
            fallback: shortcuts.copyAgain.isCustom ? shortcuts.copyAgain : nil
        )
        let customVocabulary = UserDefaults.standard.string(forKey: customVocabularyStorageKey) ?? ""
        let shortcutStartDelay = max(0, UserDefaults.standard.double(forKey: shortcutStartDelayStorageKey))
        let preserveClipboard = UserDefaults.standard.object(forKey: preserveClipboardStorageKey) == nil
            ? true
            : UserDefaults.standard.bool(forKey: preserveClipboardStorageKey)
        let keepDictationInClipboardHistory = UserDefaults.standard.bool(forKey: keepDictationInClipboardHistoryStorageKey)
        let dictationAudioInterruptionEnabled = UserDefaults.standard.bool(
            forKey: dictationAudioInterruptionEnabledStorageKey
        )
        let isPressEnterVoiceCommandEnabled = UserDefaults.standard.object(forKey: pressEnterVoiceCommandStorageKey) == nil
            ? true
            : UserDefaults.standard.bool(forKey: pressEnterVoiceCommandStorageKey)
        let soundVolume: Float = UserDefaults.standard.object(forKey: soundVolumeStorageKey) != nil
            ? UserDefaults.standard.float(forKey: soundVolumeStorageKey) : 1.0
        let alertSoundsEnabled = UserDefaults.standard.object(forKey: alertSoundsEnabledStorageKey) != nil
            ? UserDefaults.standard.bool(forKey: alertSoundsEnabledStorageKey)
            : soundVolume > 0
        
        let initialMacros: [VoiceMacro]
        if let data = UserDefaults.standard.data(forKey: "voice_macros"),
           let decoded = try? JSONDecoder().decode([VoiceMacro].self, from: data) {
            initialMacros = decoded
        } else {
            initialMacros = []
        }

        let initialAccessibility = AXIsProcessTrusted()
        let historyRetention = HistoryRetention.load(from: .standard)
        var removedAudioFileNames: [String] = []
        do {
            removedAudioFileNames = try pipelineHistoryStore.trim(to: maxPipelineHistoryCount)
        } catch {
            print("Failed to trim pipeline history during init: \(error)")
        }
        for audioFileName in removedAudioFileNames {
            Self.deleteAudioFile(audioFileName)
        }
        Self.purgeHistory(olderThan: historyRetention.cutoffDate(now: Date()), store: pipelineHistoryStore)
        Self.releaseOldAudio(store: pipelineHistoryStore)
        let savedHistory = pipelineHistoryStore.loadAllHistory()

        let selectedMicrophoneID = UserDefaults.standard.string(forKey: selectedMicrophoneStorageKey) ?? "default"

        self.hasCompletedSetup = hasCompletedSetup
        self.holdShortcut = shortcuts.hold
        self.toggleShortcut = shortcuts.toggle
        self.copyAgainShortcut = shortcuts.copyAgain
        self.savedHoldCustomShortcut = savedHoldCustomShortcut.binding
        self.savedToggleCustomShortcut = savedToggleCustomShortcut.binding
        self.savedCopyAgainCustomShortcut = savedCopyAgainCustomShortcut.binding
        self.customVocabulary = customVocabulary
        self.shortcutStartDelay = shortcutStartDelay
        self.preserveClipboard = preserveClipboard
        self.keepDictationInClipboardHistory = keepDictationInClipboardHistory
        self.dictationAudioInterruptionEnabled = dictationAudioInterruptionEnabled
        self.isPressEnterVoiceCommandEnabled = isPressEnterVoiceCommandEnabled
        self.alertSoundsEnabled = alertSoundsEnabled
        self.soundVolume = soundVolume
        self.voiceMacros = initialMacros
        self.pipelineHistory = savedHistory
        self.historyRetention = historyRetention
        self.hasAccessibility = initialAccessibility
        self.launchAtLogin = SMAppService.mainApp.status == .enabled
        self.selectedMicrophoneID = selectedMicrophoneID
        self.precomputeMacros()

        refreshAvailableMicrophones()
        installAudioDeviceObservers()

        if shortcuts.didUpdateHoldStoredValue {
            persistShortcut(shortcuts.hold, key: holdShortcutStorageKey)
        }
        if shortcuts.didUpdateToggleStoredValue {
            persistShortcut(shortcuts.toggle, key: toggleShortcutStorageKey)
        }
        if shortcuts.didUpdateCopyAgainStoredValue {
            persistShortcut(shortcuts.copyAgain, key: copyAgainShortcutStorageKey)
        }
        if savedHoldCustomShortcut.didUpdateStoredValue {
            persistOptionalShortcut(savedHoldCustomShortcut.binding, key: savedHoldCustomShortcutStorageKey)
        }
        if savedToggleCustomShortcut.didUpdateStoredValue {
            persistOptionalShortcut(savedToggleCustomShortcut.binding, key: savedToggleCustomShortcutStorageKey)
        }
        if savedCopyAgainCustomShortcut.didUpdateStoredValue {
            persistOptionalShortcut(savedCopyAgainCustomShortcut.binding, key: savedCopyAgainCustomShortcutStorageKey)
        }

        overlayManager.onStopButtonPressed = { [weak self] in
            DispatchQueue.main.async {
                self?.handleOverlayStopButtonPressed()
            }
        }
        configureFlowPill()
        startHistoryRetentionTimer()
        observeSpeechEngine()
        installTerminationObserver()

        // Clear any stale recording flag left over from an unclean exit.
        AppState.writeRecordingStateFlag(false)
    }

    deinit {
        removeAudioDeviceObservers()
        historyRetentionTimer?.invalidate()
        if let terminationObserver {
            NotificationCenter.default.removeObserver(terminationObserver)
        }
        AppState.writeRecordingStateFlag(false)
    }

    // MARK: - Speech engine

    private func observeSpeechEngine() {
        speechEngineCancellable = LocalWhisperEngine.shared.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                self?.speechEngineState = state
                // The resting pill shows "getting ready" and "unavailable".
                self?.overlayManager.setEngineStatus(FlowPillEngineStatus(state))
            }
    }

    /// Forgets a failed model load and tries again (for a "Try Again" button).
    func retrySpeechEngineLoad() {
        LocalWhisperEngine.shared.retryLoad()
    }

    /// Keeps Polish's model loaded and ready (at launch, after waking, when
    /// the Dictionary changes), so no dictation waits for it.
    func keepPolishReady() {
        let glossary = JotVocabulary.words(in: customVocabulary)
        MainActor.assumeIsolated { PolishController.shared.keepReady(glossary: glossary) }
    }

    /// On Quit, free the model before `exit()` runs ggml's static teardown,
    /// which asserts (and crashes the app) if any Metal buffer is still alive.
    /// When the model is still loading, or a failed load left buffers that
    /// whisper.cpp could not free, skip that teardown with `_exit`.
    private func installTerminationObserver() {
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.restoreAudioInterruptionIfNeeded()
            // A recording kept for Undo goes with the app.
            if let kept = self?.cancelledDictation.supersede() {
                for url in kept.fileURLs { try? FileManager.default.removeItem(at: url) }
            }
            try? FileManager.default.removeItem(at: AppState.recordingStateFlagURL())
            let polishFreed = PolishEngine.shared.shutDown()
            guard !(LocalWhisperEngine.shared.shutDown() && polishFreed) else { return }
            UserDefaults.standard.synchronize()
            fflush(stdout)
            _exit(0)
        }
    }

    private func removeAudioDeviceObservers() {
        let notificationCenter = NotificationCenter.default
        for observer in audioDeviceObservers {
            notificationCenter.removeObserver(observer)
        }
        audioDeviceObservers.removeAll()
        if let listener = defaultInputListener {
            var address = Self.defaultInputAddress
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
            defaultInputListener = nil
        }
    }

    private static let defaultInputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultInputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    private struct StoredShortcutConfiguration {
        let hold: ShortcutBinding
        let toggle: ShortcutBinding
        let copyAgain: ShortcutBinding
        let didUpdateHoldStoredValue: Bool
        let didUpdateToggleStoredValue: Bool
        let didUpdateCopyAgainStoredValue: Bool
    }

    private struct StoredOptionalShortcut {
        let binding: ShortcutBinding?
        let didUpdateStoredValue: Bool
    }

    private struct StoredShortcutLoadResult {
        let binding: ShortcutBinding?
        let hadStoredValue: Bool
        let didNormalize: Bool
    }

    private static func loadShortcutConfiguration(
        holdKey: String,
        toggleKey: String,
        copyAgainKey: String
    ) -> StoredShortcutConfiguration {
        let legacyPreset = ShortcutPreset(
            rawValue: UserDefaults.standard.string(forKey: "hotkey_option") ?? ShortcutPreset.fnKey.rawValue
        ) ?? .fnKey
        let hold = legacyPreset.binding
        let toggle = hold.withAddedModifiers(.command)
        let storedHold = loadShortcut(forKey: holdKey)
        let storedToggle = loadShortcut(forKey: toggleKey)
        let storedCopyAgain = loadShortcut(forKey: copyAgainKey)
        return StoredShortcutConfiguration(
            hold: storedHold.binding ?? hold,
            toggle: storedToggle.binding ?? toggle,
            copyAgain: storedCopyAgain.binding ?? .disabled,
            didUpdateHoldStoredValue: storedHold.binding == nil || storedHold.didNormalize,
            didUpdateToggleStoredValue: storedToggle.binding == nil || storedToggle.didNormalize,
            didUpdateCopyAgainStoredValue: storedCopyAgain.didNormalize
        )
    }

    private static func loadShortcut(forKey key: String) -> StoredShortcutLoadResult {
        guard let data = UserDefaults.standard.data(forKey: key) else {
            return StoredShortcutLoadResult(binding: nil, hadStoredValue: false, didNormalize: false)
        }
        guard let decoded = try? JSONDecoder().decode(ShortcutBinding.self, from: data) else {
            return StoredShortcutLoadResult(binding: nil, hadStoredValue: true, didNormalize: false)
        }
        let normalized = decoded.normalizedForStorageMigration()
        return StoredShortcutLoadResult(
            binding: normalized,
            hadStoredValue: true,
            didNormalize: normalized != decoded
        )
    }

    private static func loadSavedCustomShortcut(
        forKey key: String,
        fallback: ShortcutBinding?
    ) -> StoredOptionalShortcut {
        let stored = loadShortcut(forKey: key)
        if let binding = stored.binding {
            return StoredOptionalShortcut(binding: binding, didUpdateStoredValue: stored.didNormalize)
        }

        return StoredOptionalShortcut(
            binding: fallback,
            didUpdateStoredValue: stored.hadStoredValue || fallback != nil
        )
    }

    private func persistShortcut(_ binding: ShortcutBinding, key: String) {
        let normalizedBinding = binding.normalizedForStorageMigration()
        guard let data = try? JSONEncoder().encode(normalizedBinding) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    private func persistOptionalShortcut(_ binding: ShortcutBinding?, key: String) {
        guard let binding else {
            UserDefaults.standard.removeObject(forKey: key)
            return
        }
        persistShortcut(binding, key: key)
    }

    struct SavedAudioFile {
        let fileName: String
        let fileURL: URL
    }

    static func audioStorageDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let appName = AppName.displayName
        let audioDir = appSupport.appendingPathComponent("\(appName)/audio", isDirectory: true)
        if !FileManager.default.fileExists(atPath: audioDir.path) {
            try? FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)
        }
        return audioDir
    }

    /// URL of the flag file written while the app is actively recording.
    ///
    /// External tools (voice assistants, TTS barge-in pipelines, conversation
    /// apps) can poll this file to know when the user is dictating. The file
    /// exists while `isRecording` is true and is removed when it flips false.
    /// Contents are the UNIX timestamp (seconds, float) of when recording
    /// started — useful for stale-flag detection after an unclean exit.
    ///
    /// Path: `~/Library/Application Support/Jott/is-recording` (the folder
    /// is named after the bundle, `AppName.displayName`).
    static func recordingStateFlagURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("\(AppName.displayName)/is-recording")
    }

    /// Serial queue that owns every flag-file I/O so the recording
    /// start/stop hot path never blocks on disk.
    private static let recordingStateFlagQueue = DispatchQueue(
        label: "\(AppName.bundleIdentifier).recording-state-flag"
    )

    /// Write or clear the `is-recording` flag file. Called from the
    /// `isRecording` didSet. Dispatches to a background queue so disk
    /// I/O never adds latency to recording start/stop. Failures are
    /// swallowed — this is advisory IPC and must never interrupt the
    /// recording pipeline.
    static func writeRecordingStateFlag(_ recording: Bool) {
        let timestamp = recording ? String(Date().timeIntervalSince1970) : nil
        recordingStateFlagQueue.async {
            let url = recordingStateFlagURL()
            if let timestamp {
                let dir = url.deletingLastPathComponent()
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? timestamp.write(to: url, atomically: true, encoding: .utf8)
            } else {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    static func saveAudioFile(from tempURL: URL) -> SavedAudioFile? {
        let fileName = UUID().uuidString + ".wav"
        let destURL = audioStorageDirectory().appendingPathComponent(fileName)
        do {
            try FileManager.default.copyItem(at: tempURL, to: destURL)
            return SavedAudioFile(fileName: fileName, fileURL: destURL)
        } catch {
            os_log(
                .error,
                log: recordingLog,
                "failed to persist audio file %{public}@ from %{public}@ to %{public}@ : %{public}@",
                fileName,
                tempURL.path,
                destURL.path,
                error.localizedDescription
            )
            return nil
        }
    }

    private static func deleteAudioFile(_ fileName: String) {
        let fileURL = audioStorageDirectory().appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// Deletes history rows older than the retention window, their audio, and any
    /// audio file older than the window that no row points at (runs that failed or
    /// were cancelled before reaching history).
    private static func purgeHistory(olderThan cutoff: Date?, store: PipelineHistoryStore) {
        guard let cutoff else { return }
        do {
            for audioFileName in try store.deleteEntries(olderThan: cutoff) {
                deleteAudioFile(audioFileName)
            }
        } catch {
            print("Failed to apply history retention: \(error)")
        }
        deleteAudioFiles(modifiedBefore: cutoff)
    }

    /// Deletes the recordings `HistoryAudioPolicy` no longer keeps and
    /// returns the rows that lost theirs. Reads only rows that still have one.
    @discardableResult
    private static func releaseOldAudio(store: PipelineHistoryStore) -> Set<UUID> {
        let release = Set(HistoryAudioPolicy.rowsReleasingAudio(store.loadHistoryWithAudio()).map(\.id))
        guard !release.isEmpty else { return [] }
        do {
            for audioFileName in try store.releaseAudio(ofRows: release) {
                deleteAudioFile(audioFileName)
            }
            return release
        } catch {
            os_log(.error, log: recordingLog, "could not release old recordings: %{public}@", error.localizedDescription)
            return []
        }
    }

    /// `item` with its recording forgotten.
    private static func withoutAudio(_ item: PipelineHistoryItem) -> PipelineHistoryItem {
        PipelineHistoryItem(id: item.id, timestamp: item.timestamp, rawTranscript: item.rawTranscript,
                            cleanedTranscript: item.cleanedTranscript, status: item.status, timings: item.timings,
                            customVocabulary: item.customVocabulary, audioFileName: nil, targetApp: item.targetApp)
    }

    private static func deleteAudioFiles(modifiedBefore cutoff: Date, keeping kept: Set<String> = []) {
        let fileManager = FileManager.default
        let directory = audioStorageDirectory()
        guard let fileURLs = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        for fileURL in fileURLs where !kept.contains(fileURL.lastPathComponent) {
            let modified = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            if modified < cutoff {
                try? fileManager.removeItem(at: fileURL)
            }
        }
    }

    func applyHistoryRetention() {
        guard let cutoff = historyRetention.cutoffDate(now: Date()) else { return }
        Self.purgeHistory(olderThan: cutoff, store: pipelineHistoryStore)
        pipelineHistory = pipelineHistoryStore.loadAllHistory()
    }

    private func startHistoryRetentionTimer() {
        historyRetentionTimer?.invalidate()
        historyRetentionTimer = Timer.scheduledTimer(
            withTimeInterval: HistoryRetention.sweepInterval,
            repeats: true
        ) { [weak self] _ in
            DispatchQueue.main.async {
                self?.applyHistoryRetention()
            }
        }
    }

    func clearPipelineHistory() {
        // A dictation still transcribing keeps its audio until it finishes,
        // then sees the new generation and is neither saved nor kept.
        historyClearGeneration += 1
        do {
            let removedAudioFileNames = try pipelineHistoryStore.clearAll()
            for audioFileName in removedAudioFileNames {
                Self.deleteAudioFile(audioFileName)
            }
            // Also remove audio from runs that never reached history.
            Self.deleteAudioFiles(
                modifiedBefore: .distantFuture,
                keeping: Set(transcribingAudioFileNames.values)
            )
            pipelineHistory = []
            sessionScreenWords = [:]
            PastWritingLibrary.shared.clear()
        } catch {
            errorMessage = "Unable to clear run history: \(error.localizedDescription)"
        }
    }

    func deleteHistoryEntry(id: UUID) {
        guard let index = pipelineHistory.firstIndex(where: { $0.id == id }) else { return }
        do {
            if let audioFileName = try pipelineHistoryStore.delete(id: id) {
                Self.deleteAudioFile(audioFileName)
            }
            pipelineHistory.remove(at: index)
            sessionScreenWords[id] = nil
        } catch {
            errorMessage = "Unable to delete run history entry: \(error.localizedDescription)"
        }
    }

    /// Retry from Home's history: runs the engine again on a row's kept
    /// recording. A row that came back "Nothing heard" is decoded whole,
    /// without the voice-activity gate (a genuinely different attempt); the
    /// stock-phrase filter still applies. Then everything after Whisper as
    /// for a dictation into the row's app (`finishTranscript`: rules,
    /// replacements, Polish, Style, texting style). On success the row gets the text (nothing
    /// is pasted or copied); otherwise the row is left exactly as it was.
    @MainActor
    func retryHistoryEntry(id: UUID) async -> DictationRetryResult {
        guard let item = pipelineHistory.first(where: { $0.id == id }),
              let audioFileName = item.audioFileName,
              !retryingItemIDs.contains(id) else { return .stillNothing }
        let audioURL = Self.audioStorageDirectory().appendingPathComponent(audioFileName)
        guard FileManager.default.fileExists(atPath: audioURL.path) else { return .stillNothing }

        retryingItemIDs.insert(id)
        defer { retryingItemIDs.remove(id) }
        #if JOT_ACCEPTANCE
        JotAcceptance.substituteRecording(at: audioURL)
        #endif

        let status: DictationEntry.Status = item.isError ? .failed : .nothingHeard
        let vocabulary = customVocabulary
        let replacements = replacements
        let promptVocabulary = ReplacementRules.promptVocabulary(dictionary: vocabulary, replacements: replacements)
        let pressEnterEnabled = isPressEnterVoiceCommandEnabled
        let macros = precomputedMacros
        let styles = dictationStyles
        // The same Polish and texting style as a dictation into the row's app.
        // The model warms up while Whisper runs.
        var polishRequest = PolishController.shared.request(glossary: JotVocabulary.words(in: vocabulary),
                                                            bundleIdentifier: item.targetApp?.bundleIdentifier,
                                                            appName: item.targetApp?.name)
        if let request = polishRequest { PolishEngine.shared.keepReady(request) }
        polishRequest?.waitsForModel = true
        // The row's own text is not something the user wrote before it.
        let pastWriting = polishRequest == nil ? []
            : pastWritingCandidates(for: item.targetApp?.bundleIdentifier, excluding: item.id)

        let transcription: WhisperTranscription
        do {
            transcription = try await LocalWhisperEngine.shared.transcribe(
                fileURL: audioURL,
                vocabulary: promptVocabulary,
                vad: JotHistoryMapping.retryUsesVoiceDetection(for: status)
            )
        } catch {
            return .stillNothing
        }
        let parsedTranscript = Self.parseTranscriptCommands(
            from: transcription.text,
            pressEnterCommandEnabled: pressEnterEnabled
        )
        let result = await Self.finishTranscript(
            parsedTranscript.transcript,
            macros: macros,
            targetApp: item.targetApp,
            styles: styles,
            vocabulary: vocabulary,
            replacements: replacements,
            polishRequest: polishRequest,
            textingStyle: PersonalStyleLibrary.shared,
            pastWriting: pastWriting
        )
        var timings = DictationTimings(transcription: transcription, rulesMs: result.rulesMs)
        timings.polish = result.polish
        timings.style = result.style
        let finalTranscript = result.finalTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !finalTranscript.isEmpty else { return .stillNothing }

        // The row as it is now (the transcription took a while): deleted
        // meanwhile, nothing to update; its recording name is taken from it.
        guard let current = pipelineHistory.first(where: { $0.id == id }) else { return .stillNothing }
        let updatedItem = PipelineHistoryItem(
            id: current.id,
            timestamp: current.timestamp,
            rawTranscript: parsedTranscript.transcript,
            cleanedTranscript: finalTranscript,
            status: Self.statusMessage(for: result.outcome, parsedTranscript: parsedTranscript, isRetry: true),
            timings: timings.summary,
            customVocabulary: promptVocabulary,
            audioFileName: current.audioFileName,
            // The app is the original dictation's; the length is measured
            // again from the same file, so it is the same.
            targetApp: current.targetApp
        )
        do {
            try pipelineHistoryStore.update(updatedItem)
            // A row that now has text no longer needs its recording, unless it is recent.
            let released = Self.releaseOldAudio(store: pipelineHistoryStore)
            pipelineHistory = pipelineHistory.map { item in
                let item = item.id == updatedItem.id ? updatedItem : item
                return released.contains(item.id) ? Self.withoutAudio(item) : item
            }
            return .transcribed
        } catch {
            return .stillNothing
        }
    }

    func startAccessibilityPolling() {
        accessibilityTimer?.invalidate()
        accessibilityTimer = nil
        hasAccessibility = AXIsProcessTrusted()
        if hasAccessibility {
            return
        }
        accessibilityTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.hasAccessibility = AXIsProcessTrusted()
                if self.hasAccessibility {
                    self.accessibilityTimer?.invalidate()
                    self.accessibilityTimer = nil
                }
            }
        }
    }

    func openAccessibilitySettings() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        if !trusted {
            openPrivacySettingsPane("Privacy_Accessibility")
        }
    }

    func openMicrophoneSettings() {
        openPrivacySettingsPane("Privacy_Microphone")
    }

    func requestMicrophoneAccess(completion: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            refreshAvailableMicrophones()
            DispatchQueue.main.async {
                completion(true)
            }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted {
                        self?.refreshAvailableMicrophones()
                    }
                    completion(granted)
                }
            }
        case .denied, .restricted:
            openMicrophoneSettings()
            DispatchQueue.main.async {
                completion(false)
            }
        @unknown default:
            openMicrophoneSettings()
            DispatchQueue.main.async {
                completion(false)
            }
        }
    }

    private func openPrivacySettingsPane(_ pane: String) {
        let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")
        if let url = settingsURL {
            NSWorkspace.shared.open(url)
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // Revert the toggle on failure without re-triggering didSet
            let current = SMAppService.mainApp.status == .enabled
            if current != launchAtLogin {
                launchAtLogin = current
            }
        }
    }

    func refreshLaunchAtLoginStatus() {
        let current = SMAppService.mainApp.status == .enabled
        if current != launchAtLogin {
            launchAtLogin = current
        }
    }

    func refreshAvailableMicrophones() {
        guard !isRecording, !audioRecorder.isRecording else {
            needsMicrophoneRefreshAfterRecording = true
            return
        }

        needsMicrophoneRefreshAfterRecording = false
        availableMicrophones = AudioDevice.availableInputDevices()
    }

    private func refreshAvailableMicrophonesIfNeeded() {
        guard needsMicrophoneRefreshAfterRecording else { return }
        refreshAvailableMicrophones()
    }

    private func installAudioDeviceObservers() {
        removeAudioDeviceObservers()

        let notificationCenter = NotificationCenter.default
        let refreshOnAudioDeviceChange: (Notification) -> Void = { [weak self] notification in
            guard let device = notification.object as? AVCaptureDevice,
                  device.hasMediaType(.audio) else {
                return
            }
            self?.refreshAvailableMicrophones()
        }

        audioDeviceObservers.append(
            notificationCenter.addObserver(
                forName: AVCaptureDevice.wasConnectedNotification,
                object: nil,
                queue: .main,
                using: refreshOnAudioDeviceChange
            )
        )
        audioDeviceObservers.append(
            notificationCenter.addObserver(
                forName: AVCaptureDevice.wasDisconnectedNotification,
                object: nil,
                queue: .main,
                using: refreshOnAudioDeviceChange
            )
        )

        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.refreshAvailableMicrophones()
        }
        var address = Self.defaultInputAddress
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener) == noErr {
            defaultInputListener = listener
        }
    }

    var usesFnShortcut: Bool {
        holdShortcut.usesFnKey || toggleShortcut.usesFnKey || copyAgainShortcut.usesFnKey
    }

    var hasEnabledHoldShortcut: Bool {
        !holdShortcut.isDisabled
    }

    var hasEnabledToggleShortcut: Bool {
        !toggleShortcut.isDisabled
    }

    var shortcutStatusText: String {
        if hotkeyMonitoringErrorMessage != nil {
            return "Global shortcuts unavailable"
        }

        switch (hasEnabledHoldShortcut, hasEnabledToggleShortcut) {
        case (true, true):
            return "Hold \(holdShortcut.displayName) to dictate, or press \(toggleShortcut.displayName) for hands-free"
        case (true, false):
            return "Hold \(holdShortcut.displayName) to dictate"
        case (false, true):
            return "Press \(toggleShortcut.displayName) to dictate hands-free"
        case (false, false):
            return "No dictation shortcut enabled"
        }
    }

    var shortcutStartDelayMilliseconds: Int {
        Int((shortcutStartDelay * 1000).rounded())
    }

    func savedCustomShortcut(for role: ShortcutRole) -> ShortcutBinding? {
        switch role {
        case .hold:
            return savedHoldCustomShortcut
        case .toggle:
            return savedToggleCustomShortcut
        case .copyAgain:
            return savedCopyAgainCustomShortcut
        case .openIsland:
            return nil
        }
    }

    @discardableResult
    func setShortcut(_ binding: ShortcutBinding, for role: ShortcutRole) -> String? {
        let binding = binding.normalizedForStorageMigration()

        if role == .hold || role == .toggle {
            let otherDictationBinding = role == .hold ? toggleShortcut : holdShortcut
            guard !binding.conflicts(with: otherDictationBinding) else {
                return "The dictation key and the hands-free shortcut must be different."
            }
        }

        if role != .copyAgain, binding.conflicts(with: copyAgainShortcut) {
            return JotShortcutConflict.dictationKeyIsPasteLast
        }
        if role != .openIsland, binding.conflicts(with: openIslandShortcut) {
            return JotShortcutConflict.isOpenJott
        }
        if role == .openIsland {
            if binding.kind == .modifierKey { return JotShortcutConflict.openJottNeedsAKey }
            if binding.conflicts(with: holdShortcut) || binding.conflicts(with: toggleShortcut) {
                return JotShortcutConflict.openJottIsDictation
            }
        }
        if role == .copyAgain {
            if binding.conflicts(with: holdShortcut) {
                return JotShortcutConflict.pasteLastIsDictationKey
            }
            if binding.conflicts(with: toggleShortcut) {
                return JotShortcutConflict.pasteLastIsHandsFree
            }
        }

        switch role {
        case .hold:
            if binding.isCustom {
                savedHoldCustomShortcut = binding
            }
            holdShortcut = binding
        case .toggle:
            if binding.isCustom {
                savedToggleCustomShortcut = binding
            }
            toggleShortcut = binding
        case .copyAgain:
            if binding.isCustom {
                savedCopyAgainCustomShortcut = binding
            }
            copyAgainShortcut = binding
        case .openIsland:
            openIslandShortcut = binding
        }

        return nil
    }

    func startHotkeyMonitoring() {
        shouldMonitorHotkeys = true
        hotkeyManager.onShortcutEvent = { [weak self] event in
            // Read where the event is emitted: whether this hold-key press was
            // part of a chord, and when it happened.
            let wasChord = self?.hotkeyManager.holdChordSeen ?? false
            let at = ProcessInfo.processInfo.systemUptime
            // The session state moves on now, inside the event tap's callback
            // (the tap runs on the main run loop), so the very next key event
            // already sees it: fn down followed by Space in the same run-loop
            // turn must find the hold session and latch, or that Space would
            // reach the app. Only the work that follows (starting the
            // recorder, the pill, alerts) waits for the next turn.
            guard Thread.isMainThread else {
                DispatchQueue.main.async {
                    guard let self else { return }
                    let step = self.advanceShortcutSession(event)
                    self.performShortcutStep(event, step, holdWasChord: wasChord, at: at)
                }
                return
            }
            guard let self else { return }
            let step = self.advanceShortcutSession(event)
            DispatchQueue.main.async {
                self.performShortcutStep(event, step, holdWasChord: wasChord, at: at)
            }
        }
        hotkeyManager.onEscapeKeyPressed = { [weak self] in
            self?.handleEscapeKeyPress() ?? false
        }
        hotkeyManager.onUndoKeyPressed = { [weak self] in
            guard let self else { return }
            // ⌘Z inside the island undoes the island's own edit, never "get
            // my words back" for the app behind it.
            guard !self.overlayManager.islandHasKeyboard() else { return }
            self.undoRecovery.undoPressed(at: ProcessInfo.processInfo.systemUptime,
                                          frontmostProcess: NSWorkspace.shared.frontmostApplication?.processIdentifier)
        }
        hotkeyManager.onPasteKeyPressed = { [weak self] in
            self?.overlayManager.pasteKeyPressed()
        }
        hotkeyManager.holdSessionIsActive = { [weak self] in
            self?.shortcutSessionController.acceptsLatch ?? false
        }
        restartHotkeyMonitoring()
    }

    func suspendHotkeyMonitoringForShortcutCapture() {
        isCapturingShortcut = true
        restartHotkeyMonitoring()
    }

    func resumeHotkeyMonitoringAfterShortcutCapture() {
        isCapturingShortcut = false
        restartHotkeyMonitoring()
    }

    private var activeShortcutConfiguration: ShortcutConfiguration {
        ShortcutConfiguration(
            hold: holdShortcut,
            toggle: toggleShortcut,
            copyAgain: copyAgainShortcut,
            openIsland: overlayManager.islandEnabled ? openIslandShortcut : .disabled
        )
    }

    private func restartHotkeyMonitoring() {
        guard shouldMonitorHotkeys, !isCapturingShortcut, !isAwaitingMicrophonePermission else {
            hotkeyManager.stop()
            isHoldShortcutPressed = false
            return
        }

        do {
            try hotkeyManager.start(configuration: activeShortcutConfiguration)
            hotkeyMonitoringErrorMessage = nil
        } catch {
            hotkeyMonitoringErrorMessage = error.localizedDescription
            os_log(.error, log: recordingLog, "Hotkey monitoring failed to start: %{public}@", error.localizedDescription)
        }
    }

    /// What the session controller decided for one shortcut event, and the
    /// mode it was in before.
    private struct ShortcutStep {
        let modeBefore: RecordingTriggerMode?
        let action: DictationShortcutAction?
        /// The controller's session after this event: the one started,
        /// ended or switched.
        let session: UInt64
        /// "Open Jott" arrived while the hold key was down (fn J): that hold
        /// session's recording is dropped silently.
        var droppedHoldSession: UInt64? = nil
    }

    /// Main thread, synchronously with the key event. Pure session state:
    /// nothing here may block or touch the recorder.
    private func advanceShortcutSession(_ event: ShortcutEvent) -> ShortcutStep {
        // Paste last dictation never reaches the dictation session.
        guard event != .copyAgainTriggered else {
            return ShortcutStep(modeBefore: nil, action: nil, session: shortcutSessionController.session)
        }
        if event == .openIslandTriggered {
            // fn J: the fn press was not a dictation. End its session now, so
            // fn's release finds nothing to stop.
            var step = ShortcutStep(modeBefore: nil, action: nil, session: shortcutSessionController.session)
            if shortcutSessionController.activeMode == .hold {
                step.droppedHoldSession = shortcutSessionController.session
                shortcutSessionController.reset()
            }
            return step
        }
        let modeBefore = shortcutSessionController.activeMode
        // A new dictation may start while earlier ones are still transcribing
        // (they are typed first, in order), so transcribing never blocks it.
        let action = shortcutSessionController.handle(event: event, isTranscribing: false)
        return ShortcutStep(modeBefore: modeBefore, action: action, session: shortcutSessionController.session)
    }

    /// Main thread, the turn after the key event: acts on the session's decision.
    private func performShortcutStep(
        _ event: ShortcutEvent,
        _ step: ShortcutStep,
        holdWasChord: Bool = false,
        at time: TimeInterval = 0
    ) {
        var heldFor: TimeInterval?
        switch event {
        case .holdActivated:
            isHoldShortcutPressed = true
            holdPressedAt = time
        case .holdDeactivated:
            isHoldShortcutPressed = false
            heldFor = holdPressedAt.map { time - $0 }
            holdPressedAt = nil
        default: break
        }
        if event == .openIslandTriggered {
            if let session = step.droppedHoldSession { dropHoldRecording(session: session) }
            overlayManager.toggleIsland()
            return
        }
        if event == .copyAgainTriggered {
            copyLastTranscriptToPasteboard()
            return
        }

        let modeBefore = step.modeBefore
        guard let action = step.action else { return }

        // A hold dictation that ends on the key's release this fast was a tap.
        if action == .stop, modeBefore == .hold, event == .holdDeactivated,
           let heldFor, HoldTap.isTap(heldFor: heldFor, wasChord: holdWasChord) {
            handleHoldKeyTap(session: step.session)
            return
        }

        switch action {
        case .start(let mode):
            // A later event in the same turn may already have ended it.
            guard shortcutSessionController.isCurrent(step.session) else { return }
            os_log(.info, log: recordingLog, "Shortcut start fired for mode %{public}@", mode.rawValue)
            scheduleShortcutStart(mode: mode, session: step.session)
        case .stop:
            // Only the recording this session started.
            guard recordingSession == step.session else { return }
            cancelPendingShortcutStart()
            guard isRecording else {
                recordingSession = nil
                activeRecordingTriggerMode = nil
                syncPill()
                return
            }
            stopAndTranscribe()
        case .switchedToToggle:
            guard recordingSession == step.session else { return }
            #if JOT_ACCEPTANCE
            JotAcceptance.log("hands_free", ["via": event == .latchActivated ? "latch" : "toggle"])
            #endif
            if isRecording {
                activeRecordingTriggerMode = .toggle
                overlayManager.setRecordingTriggerMode(.toggle, animated: true)
            } else if pendingShortcutStartMode != nil {
                pendingShortcutStartMode = .toggle
            }
        }
    }

    /// Esc, inside the event tap. Reads the session controller, which is
    /// current at this moment (AppState's own recording state may still be a
    /// turn behind). Holding the dictation key: Esc is not Jott's and cancels
    /// nothing. Hands-free: cancels that recording only; dictations still
    /// transcribing carry on. Nothing recording: cancels every dictation
    /// still transcribing.
    private func handleEscapeKeyPress() -> Bool {
        switch shortcutSessionController.activeMode {
        case .hold:
            return false
        case .toggle:
            shortcutSessionController.reset()
            cancelHandsFreeRecording()
            return true
        case nil:
            if isRecording { return false }
            // Esc in the open island closes the island, never a dictation.
            if overlayManager.islandHasKeyboard() { return false }
            guard isTranscribing else { return false }
            cancelTranscription()
            return true
        }
    }

    /// Copies the last transcript to the pasteboard and pastes it into the
    /// focused app. Reuses the dictation paste pipeline so
    /// preserveClipboard is honored and the synthetic Cmd+V waits for the
    /// trigger shortcut to be fully released.
    /// Right after ⌘Z took back a polished paste, it types the rule-cleaned
    /// text instead ("Get my words back", `UndoRecovery`).
    func copyLastTranscriptToPasteboard() {
        guard !lastTranscript.isEmpty else { return }
        let text = undoRecovery.takeRuleText(at: ProcessInfo.processInfo.systemUptime) ?? lastTranscript
        let frontmost = NSWorkspace.shared.frontmostApplication
        // Joins the same line as dictations, so it never overlaps a paste.
        nextPasteLastID &+= 1
        deliveryQueue.expect(nextPasteLastID)
        deliveryQueue.resolve(nextPasteLastID, .text(TextDelivery(
            text: text, bundleIdentifier: frontmost?.bundleIdentifier,
            keptWords: PasteNames.words(in: JotVocabulary.words(in: customVocabulary)),
            pressEnter: false, historyEntry: nil, targetProcess: frontmost?.processIdentifier,
            timings: nil, microphoneDisconnected: false)))
        pumpDelivery()
    }

    /// The island's Return: types `text` into the app that was in front when
    /// it opened, through the same line as dictations (joined to the text
    /// around the cursor, the clipboard put back), once the keys are up.
    func pasteFromIsland(_ text: String, process: pid_t?, bundleIdentifier: String?) {
        guard !text.isEmpty else { return }
        nextPasteLastID &+= 1
        deliveryQueue.expect(nextPasteLastID)
        deliveryQueue.resolve(nextPasteLastID, .text(TextDelivery(
            text: text, bundleIdentifier: bundleIdentifier,
            keptWords: PasteNames.words(in: JotVocabulary.words(in: customVocabulary)),
            pressEnter: false, historyEntry: nil, targetProcess: process,
            timings: nil, microphoneDisconnected: false)))
        pumpDelivery()
    }

    /// Why Jott can't work right now, for the island's resting pill:
    /// Accessibility off, the microphone refused, or another app holding
    /// secure keyboard entry (then the event tap never sees fn).
    func refreshIslandBlocker() {
        guard overlayManager.islandEnabled else { return }
        let blocker: IslandBlocker?
        if !AXIsProcessTrusted() {
            blocker = .accessibility
        } else if [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .audio)) {
            blocker = .microphone
        } else if IsSecureEventInputEnabled() {
            let app = NSWorkspace.shared.frontmostApplication
            let own = app?.processIdentifier == ProcessInfo.processInfo.processIdentifier
            blocker = .secureInput(appName: own ? nil : app?.localizedName)
        } else {
            blocker = nil
        }
        overlayManager.setBlocker(blocker)
    }

    func toggleRecording() {
        os_log(.info, log: recordingLog, "toggleRecording() called, isRecording=%{public}d", isRecording)
        cancelPendingShortcutStart()
        if isRecording {
            stopAndTranscribe()
        } else {
            recordingSession = shortcutSessionController.beginManual(mode: .toggle)
            startRecording(triggerMode: .toggle)
        }
    }

    private func handleOverlayStopButtonPressed() {
        guard isRecording, activeRecordingTriggerMode == .toggle else { return }
        stopAndTranscribe()
    }

    /// Wires the always-visible Flow pill: click to start hands-free, the
    /// cancel button, its context menu, setup gating and key-chip labels.
    private func configureFlowPill() {
        overlayManager.onPillClicked = { [weak self] in
            DispatchQueue.main.async {
                // Like the shortcuts, a click may start a dictation while
                // earlier ones are still transcribing.
                guard let self, !self.isRecording else { return }
                self.toggleRecording()
            }
        }
        overlayManager.onCancelButtonPressed = { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                if let session = self.recordingSession { self.shortcutSessionController.reset(ifSession: session) }
                self.cancelHandsFreeRecording()
            }
        }
        overlayManager.onOpenSettings = {
            NotificationCenter.default.post(name: .showSettings, object: nil)
        }
        overlayManager.onPasteLastTranscript = { [weak self] in
            self?.copyLastTranscriptToPasteboard()
        }
        overlayManager.canPasteLastTranscript = { [weak self] in
            !(self?.lastTranscript.isEmpty ?? true)
        }
        overlayManager.isProcessing = { [weak self] in
            guard let self else { return false }
            return self.isTranscribing || self.deliveryQueue.hasWaitingItems || self.deliveryQueue.delivering != nil
        }
        if overlayManager.islandEnabled {
            islandActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                self?.refreshIslandBlocker()
            }
            DispatchQueue.main.async { [weak self] in self?.refreshIslandBlocker() }
        }
        overlaySettingsCancellables = [
            $hasCompletedSetup.sink { [weak self] completed in
                self?.overlayManager.setIdleBarEnabled(completed)
            },
            $hasAccessibility.removeDuplicates().dropFirst().sink { [weak self] _ in
                DispatchQueue.main.async { self?.refreshIslandBlocker() }
            },
            $holdShortcut.combineLatest($toggleShortcut).sink { [weak self] hold, toggle in
                self?.overlayManager.setShortcutLabels(
                    hold: Self.flowPillKeyLabel(hold),
                    toggle: Self.flowPillKeyLabel(toggle)
                )
            },
        ]
    }

    /// Shortcut name for the pill's key chip; the Fn key is spelled "fn".
    private static func flowPillKeyLabel(_ binding: ShortcutBinding) -> String? {
        guard !binding.isDisabled else { return nil }
        return binding.displayName
            .components(separatedBy: " + ")
            .map { $0 == "Fn" || $0 == "Fn 🌐" ? "fn" : $0 }
            .joined(separator: " + ")
    }

    /// Esc or the pill's X on a hands-free recording: that recording only.
    /// Dictations still transcribing carry on and are delivered. The caller
    /// has already ended the shortcut session.
    private func cancelHandsFreeRecording() {
        guard isRecording || pendingShortcutStartMode != nil else {
            recordingSession = nil
            return
        }
        #if JOT_ACCEPTANCE
        JotAcceptance.log("cancelled", ["while": "recording"])
        #endif

        cancelPendingShortcutStart()
        recordingSession = nil
        activeRecordingTriggerMode = nil
        recordingTargetApp = nil
        recordingScreenCapture = nil
        audioRecorder.onRecordingReady = nil
        audioRecorder.onRecordingFailure = nil
        audioRecorder.onRecordingInterrupted = nil
        audioLevelCancellable?.cancel()
        audioLevelCancellable = nil
        cancelRecordingInitializationTimer()
        let wasRecording = isRecording
        isRecording = false
        errorMessage = nil
        statusText = "Cancelled"
        syncPill()
        // Finish the file instead of throwing it away: a long enough
        // recording is kept for a few seconds behind "Undo".
        if wasRecording {
            // Until the file is finished and the Undo decided, waiting
            // notices hold back (they must not take the Undo card's place).
            awaitingCancelledRecording = true
            audioRecorder.stopRecording { [weak self] fileURL in
                self?.awaitingCancelledRecording = false
                self?.offerUndoForCancelledRecordings(fileURL.map { [$0] } ?? [])
                self?.syncPill()
            }
        }
        restoreAudioInterruptionIfNeeded()
        endCriticalDictationActivity()
        refreshAvailableMicrophonesIfNeeded()
        if !isRecording && !isTranscribing && statusText == "Cancelled" {
            scheduleReadyStatusReset(after: 2, matching: ["Cancelled"])
        }
    }

    /// Esc while transcribing (also while waiting for the model to load).
    /// Everything goes back to rest at once; the abandoned dictation's late
    /// result, error or cancellation is ignored when it arrives, apart from
    /// deleting its own temporary file.
    private func cancelTranscription() {
        guard isTranscribing else { return }
        #if JOT_ACCEPTANCE
        JotAcceptance.log("cancelled", ["while": "transcribing"])
        #endif

        // Oldest first: the order they stopped, which is the order Undo
        // brings them back in.
        let ids = dictationOwnership.inFlight
        dictationOwnership.abandon()
        for task in transcriptionTasks.values { task.cancel() }
        transcriptionTasks = [:]
        let files = ids.compactMap { transcribingAudioFileNames[$0] }
            .map { Self.audioStorageDirectory().appendingPathComponent($0) }
        transcribingAudioFileNames = [:]
        for id in ids {
            deliveryQueue.cancel(id)
            dictationTargetProcess[id] = nil
        }
        isTranscribing = false
        errorMessage = nil
        statusText = "Cancelled"
        // Every cancelled recording waits behind one Undo (offered before the
        // pill is settled, so waiting notices do not take the card's place).
        offerUndoForCancelledRecordings(files)
        syncPill()
        pumpDelivery()
        endCriticalDictationActivity()
        refreshAvailableMicrophonesIfNeeded()
        if !isRecording && !isTranscribing && statusText == "Cancelled" {
            scheduleReadyStatusReset(after: 2, matching: ["Cancelled"])
        }
    }

    // MARK: - Undo after cancel

    static let cancelledNotice = "Dictation cancelled"

    /// A cancelled recording, finished on disk (main thread). At least
    /// `CancelledDictationUndo.minimumSeconds` long and nothing new started:
    /// kept, and the pill offers "Undo" for a few seconds. Otherwise deleted,
    /// as a cancel always did. Nothing is written to history either way.
    private func offerUndoForCancelledRecordings(_ fileURLs: [URL]) {
        var kept: [CancelledDictationUndo.File] = []
        for fileURL in fileURLs {
            let seconds = WhisperAudio.durationSeconds(of: fileURL)
            // A recording started since the cancel supersedes the offer, as
            // it would have ended it had it come first.
            if !isRecording, CancelledDictationUndo.shouldKeep(seconds: seconds), let seconds {
                kept.append(.init(fileURL: fileURL, seconds: seconds))
            } else {
                #if JOT_ACCEPTANCE
                JotAcceptance.log("cancel_no_undo", ["file": fileURL.path, "seconds": seconds ?? -1])
                #endif
                audioRecorder.discardRecording(at: fileURL)
            }
        }
        guard !kept.isEmpty else { return }
        #if JOT_ACCEPTANCE
        JotAcceptance.log("undo_offered", ["file": kept[0].fileURL.path, "files": kept.count,
                                           "seconds": kept.map(\.seconds).reduce(0, +)])
        #endif
        let token = UUID()
        if let previous = cancelledDictation.keep(files: kept, at: Date(), token: token) {
            for url in previous.fileURLs { audioRecorder.discardRecording(at: url) }
        }
        overlayManager.showActionNotice(
            Self.cancelledNotice,
            actionTitle: "Undo",
            token: token,
            onAction: { [weak self] in self?.undoCancelledDictation(token: token) },
            onClose: { [weak self] in self?.discardCancelledDictation(token: token) }
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + CancelledDictationUndo.offerSeconds) { [weak self] in
            self?.discardCancelledDictation(token: token)
        }
    }

    /// The offer ran out or its card was closed: delete the recording.
    private func discardCancelledDictation(token: UUID) {
        guard let kept = cancelledDictation.discard(token: token) else { return }
        #if JOT_ACCEPTANCE
        JotAcceptance.log("undo_discarded", ["file": kept.fileURLs[0].path, "files": kept.files.count])
        #endif
        for url in kept.fileURLs { audioRecorder.discardRecording(at: url) }
        overlayManager.dismissActionNotice(token: token)
        syncPill()
    }

    /// "Undo": the kept recording goes through the normal pipeline (cleanup,
    /// replacements, style, history) and is pasted into whichever app is in
    /// front now. Nothing heard takes the normal "nothing heard" path.
    private func undoCancelledDictation(token: UUID) {
        guard let kept = cancelledDictation.takeForUndo(token: token, at: Date()) else { return }
        defer { syncPill() }   // the offer is over: waiting notices may show
        #if JOT_ACCEPTANCE
        JotAcceptance.log("undo_taken", ["file": kept.fileURLs[0].path, "files": kept.files.count])
        #endif
        beginCriticalDictationActivity()
        errorMessage = nil
        isTranscribing = true
        statusText = "Transcribing..."
        syncPill()
        // Undo types into the app in front when Undo is clicked.
        let targetApp = Self.frontmostTargetApp()
        let targetProcess = NSWorkspace.shared.frontmostApplication?.processIdentifier
        // Back in line in their original order.
        for url in kept.fileURLs {
            let id = dictationOwnership.begin()
            dictationTargetProcess[id] = targetProcess
            deliveryQueue.expect(id)
            transcribeRecording(at: url, dictationID: id, targetApp: targetApp, microphoneDisconnected: false)
        }
    }

    // MARK: - A tap of the hold key

    /// The hold key went down and up again too fast to be a dictation (and
    /// was not part of a chord): drop the recording silently, write nothing,
    /// and now and then show "Hold {key} and think out loud, then let go."
    private func handleHoldKeyTap(session: UInt64) {
        #if JOT_ACCEPTANCE
        JotAcceptance.log("hold_tap")
        #endif
        dropHoldRecording(session: session)
        showHoldHintIfDue()
    }

    /// Drops this hold session's recording (or pending start) silently:
    /// nothing is written, nothing typed. A newer session is left alone.
    private func dropHoldRecording(session: UInt64) {
        guard recordingSession == session else { return }
        cancelPendingShortcutStart()
        recordingSession = nil
        if isRecording {
            cancelRecordingInitializationTimer()
            activeRecordingTriggerMode = nil
            recordingTargetApp = nil
            recordingScreenCapture = nil
            audioRecorder.onRecordingReady = nil
            audioRecorder.onRecordingFailure = nil
            audioRecorder.onRecordingInterrupted = nil
            audioLevelCancellable?.cancel()
            audioLevelCancellable = nil
            isRecording = false
            statusText = "Ready"
            audioRecorder.cancelRecording()
            restoreAudioInterruptionIfNeeded()
            endCriticalDictationActivity()
            refreshAvailableMicrophonesIfNeeded()
        } else {
            activeRecordingTriggerMode = nil
        }
        syncPill()
    }

    private func showHoldHintIfDue() {
        guard let key = Self.flowPillKeyLabel(holdShortcut), holdHintPolicy.shouldShow() else { return }
        holdHintPolicy.recordShown()
        overlayManager.showHint(FlowPillHint.holdKey, keyLabel: key, for: FlowPillHint.duration)
    }

    private func scheduleShortcutStart(mode: RecordingTriggerMode, session: UInt64) {
        guard !isRecording else { return }
        cancelPendingShortcutStart(resetMode: false)
        recordingSession = session
        pendingShortcutStartMode = mode
        let delay = shortcutStartDelay

        guard delay > 0 else {
            pendingShortcutStartMode = nil
            startRecording(triggerMode: mode)
            return
        }

        pendingShortcutStartTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            } catch {
                return
            }

            await MainActor.run { [weak self] in
                guard let self, let pendingMode = self.pendingShortcutStartMode,
                      self.shortcutSessionController.isCurrent(session) else { return }
                self.pendingShortcutStartTask = nil
                self.pendingShortcutStartMode = nil
                self.startRecording(triggerMode: pendingMode)
            }
        }
    }

    private func cancelPendingShortcutStart(resetMode: Bool = true) {
        pendingShortcutStartTask?.cancel()
        pendingShortcutStartTask = nil
        if resetMode {
            pendingShortcutStartMode = nil
        }
    }

    private func startRecording(triggerMode: RecordingTriggerMode) {
        let t0 = CFAbsoluteTimeGetCurrent()
        os_log(.info, log: recordingLog, "startRecording() entered")
        guard !isRecording else { return }
        cancelPendingShortcutStart()
        // A failed model load is not retried on its own; recording now would
        // only throw the user's words away. Say why instead.
        if let failure = speechEngineState.failureMessage {
            endRecordingSession()
            activeRecordingTriggerMode = nil
            errorMessage = failure
            statusText = "Error"
            pendingNotices.append(failure)
            syncPill()
            return
        }
        guard prepareRecordingStart(triggerMode: triggerMode, startedAt: t0) else { return }
        guard ensureMicrophoneAccess() else { return }
        routeDictationAroundIsland()
        os_log(.info, log: recordingLog, "mic access check passed: %.3fms", (CFAbsoluteTimeGetCurrent() - t0) * 1000)
        onRecordingWillStart?()
        applyAudioInterruptionIfNeeded()
        beginRecording(triggerMode: triggerMode)
        os_log(.info, log: recordingLog, "startRecording() finished: %.3fms", (CFAbsoluteTimeGetCurrent() - t0) * 1000)
    }

    /// fn while the island is open: the island folds and the words go to
    /// the app behind it, as always (dictation never goes into Jott's own
    /// field).
    private func routeDictationAroundIsland() {
        guard overlayManager.islandEnabled, Thread.isMainThread else { return }
        let open = MainActor.assumeIsolated { overlayManager.isIslandOpen }
        if open { overlayManager.closeIsland() }
    }

    private func prepareRecordingStart(
        triggerMode: RecordingTriggerMode,
        startedAt: CFAbsoluteTime? = nil
    ) -> Bool {
        activeRecordingTriggerMode = triggerMode
        let isAccessibilityTrusted = AXIsProcessTrusted()
        hasAccessibility = isAccessibilityTrusted
        guard isAccessibilityTrusted else {
            errorMessage = "Accessibility permission required. Grant access in System Settings > Privacy & Security > Accessibility."
            statusText = "No Accessibility"
            activeRecordingTriggerMode = nil
            endRecordingSession()
            showAccessibilityAlert()
            return false
        }
        if let startedAt {
            os_log(.info, log: recordingLog, "accessibility check passed: %.3fms", (CFAbsoluteTimeGetCurrent() - startedAt) * 1000)
        }

        overlayManager.setRecordingTriggerMode(triggerMode, animated: false)
        return true
    }

    private func ensureMicrophoneAccess() -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            return true
        case .notDetermined:
            guard let triggerMode = activeRecordingTriggerMode else {
                return false
            }

            prepareForMicrophonePermissionPrompt(triggerMode: triggerMode)
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let strongSelf = self else { return }
                    let pendingTriggerMode = strongSelf.pendingMicrophonePermissionTriggerMode
                    strongSelf.pendingMicrophonePermissionTriggerMode = nil
                    strongSelf.isAwaitingMicrophonePermission = false
                    strongSelf.restartHotkeyMonitoring()

                    guard let triggerMode = pendingTriggerMode else { return }
                    if granted {
                        strongSelf.errorMessage = nil
                        if triggerMode == .toggle {
                            guard strongSelf.prepareRecordingStart(triggerMode: .toggle) else { return }
                            strongSelf.recordingSession = strongSelf.shortcutSessionController.beginManual(mode: .toggle)
                            strongSelf.applyAudioInterruptionIfNeeded()
                            strongSelf.beginRecording(triggerMode: .toggle)
                        } else {
                            strongSelf.statusText = "Microphone access granted. Press and hold again to record."
                            strongSelf.scheduleReadyStatusReset(
                                after: 2,
                                matching: ["Microphone access granted. Press and hold again to record."]
                            )
                        }
                    } else {
                        strongSelf.errorMessage = "Microphone permission denied. Grant access in System Settings > Privacy & Security > Microphone."
                        strongSelf.statusText = "No Microphone"
                        strongSelf.activeRecordingTriggerMode = nil
                        strongSelf.endRecordingSession()
                        strongSelf.showMicrophonePermissionAlert()
                    }
                }
            }
            return false
        default:
            errorMessage = "Microphone permission denied. Grant access in System Settings > Privacy & Security > Microphone."
            statusText = "No Microphone"
            activeRecordingTriggerMode = nil
            endRecordingSession()
            showMicrophonePermissionAlert()
            return false
        }
    }

    private func prepareForMicrophonePermissionPrompt(triggerMode: RecordingTriggerMode) {
        isAwaitingMicrophonePermission = true
        pendingMicrophonePermissionTriggerMode = triggerMode
        hotkeyManager.stop()
        endRecordingSession()
        activeRecordingTriggerMode = nil
        recordingTargetApp = nil
        recordingScreenCapture = nil
        cancelRecordingInitializationTimer()
        audioRecorder.onRecordingReady = nil
        audioRecorder.onRecordingFailure = nil
        audioLevelCancellable?.cancel()
        audioLevelCancellable = nil
        overlayManager.dismiss()
    }

    private func applyAudioInterruptionIfNeeded() {
        guard dictationAudioInterruptionEnabled, activeAudioInterruption == nil else { return }

        let wasMuted = SystemAudioStatus.isDefaultOutputMuted()
        if wasMuted {
            activeAudioInterruption = .muted(previouslyMuted: true)
        } else if SystemAudioStatus.setDefaultOutputMuted(true) {
            activeAudioInterruption = .muted(previouslyMuted: false)
        }
    }

    private func restoreAudioInterruptionIfNeeded() {
        guard let activeAudioInterruption else { return }
        self.activeAudioInterruption = nil

        switch activeAudioInterruption {
        case .muted(let previouslyMuted):
            if !previouslyMuted {
                _ = SystemAudioStatus.setDefaultOutputMuted(false)
            }
        }
    }

    private func beginCriticalDictationActivity() {
        guard !automaticTerminationDisabled else { return }
        ProcessInfo.processInfo.disableAutomaticTermination("\(AppName.displayName) dictation in progress")
        automaticTerminationDisabled = true
    }

    private func endCriticalDictationActivity() {
        // Only once nothing is recorded or transcribed any more.
        guard automaticTerminationDisabled, !isRecording, !isTranscribing else { return }
        ProcessInfo.processInfo.enableAutomaticTermination("\(AppName.displayName) dictation in progress")
        automaticTerminationDisabled = false
    }

    private func beginRecording(triggerMode: RecordingTriggerMode) {
        os_log(.info, log: recordingLog, "beginRecording() entered")
        // A new dictation ends any Undo still on offer (the pill's card goes too).
        if let kept = cancelledDictation.supersede() {
            for url in kept.fileURLs { audioRecorder.discardRecording(at: url) }
            overlayManager.dismissActionNotice(token: kept.token)
        }
        beginCriticalDictationActivity()
        errorMessage = nil

        isRecording = true
        statusText = "Starting..."
        recordingTargetApp = Self.frontmostTargetApp()
        // What is on screen there, read off the main thread within a few
        // tens of milliseconds (nothing when the setting is off, when it is
        // this app or a password manager, or a password field is in front).
        recordingScreenCapture = recordingTargetApp == nil ? nil
            : NSWorkspace.shared.frontmostApplication.flatMap { ScreenContextReader.shared.start(for: $0) }
        // Polish's model is kept loaded (`keepPolishReady`); for a messaging
        // app the texting style loads what picks the examples Polish sees.
        let glossary = JotVocabulary.words(in: customVocabulary)
        let targetApp = recordingTargetApp
        let polishRequest = MainActor.assumeIsolated {
            PolishController.shared.dictationStarted(glossary: glossary, bundleIdentifier: targetApp?.bundleIdentifier,
                                                     appName: targetApp?.name)
        }
        let kind = AppKindTable.kind(forBundleIdentifier: targetApp?.bundleIdentifier)
        if polishRequest != nil, PersonalStyleHints.messagingKinds.contains(kind) {
            DispatchQueue.global(qos: .utility).async { PersonalStyleLibrary.shared.warm() }
        }
        // The texts typed into this app before give Polish their names and
        // terms; where the user may ask for a message they are also embedded
        // (once each, kept in memory), so picking a reference takes milliseconds.
        let pastWriting = polishRequest == nil ? [] : pastWritingCandidates(for: targetApp?.bundleIdentifier)
        if !pastWriting.isEmpty, PolishStep.composes(in: kind) {
            DispatchQueue.global(qos: .utility).async { PastWritingLibrary.shared.warm(pastWriting) }
        }
        // Most of Polish's context is known now (the app, how the user texts,
        // the names and terms typed there, what is on screen): the model
        // processes it while the user speaks. A reference for a message the
        // user asks for, the note about a spoken list and the transcript are
        // left for after Whisper. The context is built again when the text
        // is ready; whatever matches is kept (`PolishLlama.prepare`).
        if let polishRequest {
            let capture = recordingScreenCapture
            Task.detached(priority: .userInitiated) {
                var request = polishRequest
                if let screenContext = await capture?.context() {
                    request.context.screen = ScreenContextPrompt.hint(
                        from: screenContext, names: ScreenContextTerms.terms(in: screenContext, excluding: glossary))
                }
                _ = Self.addWriting(to: &request.context, kind: kind, dictation: nil,
                                    textingStyle: PersonalStyleLibrary.shared, pastWriting: pastWriting, dictionary: glossary)
                PolishEngine.shared.prepare(request)
            }
        }
        #if JOT_ACCEPTANCE
        JotAcceptance.log("recording_started", [
            "mode": (activeRecordingTriggerMode ?? triggerMode).rawValue,
            "target": recordingTargetApp?.bundleIdentifier ?? ""])
        #endif

        let timingGeneration = audioRecorder.prepareRecordingTiming()

        // Show initializing dots only if engine takes longer than 0.2s to start
        var overlayShown = false
        cancelRecordingInitializationTimer()
        let initTimer = DispatchSource.makeTimerSource(queue: .main)
        recordingInitializationTimer = initTimer
        initTimer.schedule(deadline: .now() + 0.2)
        initTimer.setEventHandler { [weak self] in
            guard let self, !overlayShown else { return }
            overlayShown = true
            os_log(.info, log: recordingLog, "engine slow — showing initializing overlay")
            self.overlayManager.showInitializing(
                mode: self.activeRecordingTriggerMode ?? triggerMode
            )
        }
        initTimer.resume()

        // Transition to waveform when first real audio arrives (any non-zero RMS)
        let deviceUID = selectedMicrophoneID
        audioRecorder.onRecordingReady = { [weak self] captureStartedAt in
            // The recorder already delivers on main after validating the generation.
            // Do not enqueue again: cancellation could invalidate it between main-queue blocks.
            guard let self, self.isRecording, self.activeRecordingTriggerMode != nil else { return }
            self.cancelRecordingInitializationTimer()
            os_log(.info, log: recordingLog, "first real audio — transitioning to waveform")
            self.statusText = "Recording..."
            if overlayShown {
                self.overlayManager.transitionToRecording(
                    mode: self.activeRecordingTriggerMode ?? triggerMode,
                    startedAt: captureStartedAt,
                    showsRecordingTimer: false
                )
            } else {
                self.overlayManager.showRecording(
                    mode: self.activeRecordingTriggerMode ?? triggerMode,
                    startedAt: captureStartedAt,
                    showsRecordingTimer: false
                )
            }
            overlayShown = true
            self.playAlertSound(named: "Tink")
        }
        audioRecorder.onRecordingFailure = { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.cancelRecordingInitializationTimer()
                self.handleRecordingFailure(error)
            }
        }
        // The microphone was unplugged (or failed) mid-recording: transcribe
        // what was recorded, then say so. Delivered on the main queue.
        audioRecorder.onRecordingInterrupted = { [weak self] fileURL, error in
            guard let self, self.isRecording else {
                if let fileURL { self?.audioRecorder.discardRecording(at: fileURL) }
                return
            }
            os_log(.error, log: recordingLog, "recording interrupted: %{public}@", error.localizedDescription)
            guard fileURL != nil else {
                self.handleRecordingFailure(error)
                return
            }
            let dictation = self.enterTranscribingState()
            self.transcribeRecording(
                at: fileURL,
                dictationID: dictation.id,
                targetApp: dictation.targetApp,
                screen: dictation.screen,
                microphoneDisconnected: true
            )
        }

        // Start engine on background thread so UI isn't blocked
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let t0 = CFAbsoluteTimeGetCurrent()
            do {
                try self.audioRecorder.startRecording(deviceUID: deviceUID, timingGeneration: timingGeneration)
                os_log(.info, log: recordingLog, "audioRecorder.startRecording() done: %.3fms", (CFAbsoluteTimeGetCurrent() - t0) * 1000)
                DispatchQueue.main.async { [self] in
                    guard self.isRecording, self.activeRecordingTriggerMode != nil else { return }
                    self.audioLevelCancellable = self.audioRecorder.$audioLevel
                        .receive(on: DispatchQueue.main)
                        .sink { [weak self] level in
                            self?.overlayManager.updateAudioLevel(level)
                        }
                }
            } catch {
                DispatchQueue.main.async {
                    self.cancelRecordingInitializationTimer()
                    guard self.isRecording || self.activeRecordingTriggerMode != nil else { return }
                    self.handleRecordingFailure(error)
                }
            }
        }
    }

    /// The recording could not start, or failed before anything was recorded.
    /// Only this recording's state is touched: dictations still transcribing
    /// (a recording may start while they are) carry on and are delivered.
    private func handleRecordingFailure(_ error: Error) {
        cancelRecordingInitializationTimer()
        audioRecorder.onRecordingReady = nil
        audioRecorder.onRecordingFailure = nil
        audioRecorder.onRecordingInterrupted = nil
        audioLevelCancellable?.cancel()
        audioLevelCancellable = nil
        audioRecorder.cleanup()
        restoreAudioInterruptionIfNeeded()
        isRecording = false
        activeRecordingTriggerMode = nil
        recordingTargetApp = nil
        recordingScreenCapture = nil
        endRecordingSession()
        endCriticalDictationActivity()
        statusText = "Error"
        if case AudioRecorderError.microphoneDisconnected = error {
            errorMessage = Self.microphoneDisconnectedNotice
            pendingNotices.append(Self.microphoneDisconnectedNotice)
        } else {
            errorMessage = formattedRecordingStartError(error)
        }
        syncPill()
        refreshAvailableMicrophonesIfNeeded()
    }

    private func formattedRecordingStartError(_ error: Error) -> String {
        if let recorderError = error as? AudioRecorderError {
            return "Failed to start recording: \(recorderError.localizedDescription)"
        }

        let lower = error.localizedDescription.lowercased()
        if lower.contains("operation couldn't be completed") || lower.contains("operation could not be completed") {
            return "Failed to start recording: Audio input error. Verify microphone access is granted and a working mic is selected in System Settings > Sound > Input."
        }

        let nsError = error as NSError
        if nsError.domain == NSOSStatusErrorDomain {
            return "Failed to start recording (audio subsystem error \(nsError.code)). Check microphone permissions and selected input device."
        }

        return "Failed to start recording: \(error.localizedDescription)"
    }

    func showMicrophonePermissionAlert() {
        let alert = NSAlert()
        alert.messageText = "Microphone Permission Required"
        alert.informativeText = "\(AppName.displayName) cannot record audio without Microphone access.\n\nGo to System Settings > Privacy & Security > Microphone and enable \(AppName.displayName)."
        alert.alertStyle = .critical
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Dismiss")
        alert.icon = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: nil)

        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            openMicrophoneSettings()
        }
    }

    func showAccessibilityAlert() {
        let alert = NSAlert()
        alert.messageText = "Accessibility Permission Required"
        alert.informativeText = "\(AppName.displayName) cannot type transcriptions without Accessibility access.\n\nGo to System Settings > Privacy & Security > Accessibility and enable \(AppName.displayName)."
        alert.alertStyle = .critical
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Dismiss")
        alert.icon = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)

        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            openAccessibilitySettings()
        }
    }

    private func precomputeMacros() {
        precomputedMacros = voiceMacros.map { macro in
            PrecomputedMacro(
                original: macro,
                normalizedCommand: Self.normalize(macro.command)
            )
        }
    }

    /// Lowercased, punctuation removed, runs of spaces and line breaks (Whisper
    /// separates its segments with new lines) collapsed to one space.
    private static func normalize(_ text: String) -> String {
        let lowercased = text.lowercased()
        let strippedPunctuation = lowercased.components(separatedBy: CharacterSet.punctuationCharacters).joined()
        return strippedPunctuation
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    private static func parseTranscriptCommands(
        from transcript: String,
        pressEnterCommandEnabled: Bool
    ) -> TranscriptCommandParsingResult {
        guard pressEnterCommandEnabled else {
            return TranscriptCommandParsingResult(
                transcript: transcript.trimmingCharacters(in: .whitespacesAndNewlines),
                shouldPressEnterAfterPaste: false
            )
        }

        let fullRange = NSRange(transcript.startIndex..<transcript.endIndex, in: transcript)
        guard
            let match = trailingPressEnterCommandPattern.firstMatch(in: transcript, range: fullRange),
            let commandRange = Range(match.range, in: transcript)
        else {
            return TranscriptCommandParsingResult(
                transcript: transcript.trimmingCharacters(in: .whitespacesAndNewlines),
                shouldPressEnterAfterPaste: false
            )
        }

        var strippedTranscript = transcript
        strippedTranscript.removeSubrange(commandRange)

        return TranscriptCommandParsingResult(
            transcript: strippedTranscript.trimmingCharacters(in: .whitespacesAndNewlines),
            shouldPressEnterAfterPaste: true
        )
    }

    private static func statusMessage(
        for outcome: TranscriptProcessingOutcome,
        parsedTranscript: TranscriptCommandParsingResult,
        isRetry: Bool = false
    ) -> String {
        let status = outcome.statusMessage(isRetry: isRetry)
        guard parsedTranscript.shouldPressEnterAfterPaste else { return status }
        return "\(status); detected press enter command"
    }

    func playAlertSound(named name: String) {
        guard alertSoundsEnabled else { return }

        let sound = NSSound(named: name)
        sound?.volume = soundVolume
        sound?.play()
    }

    private static func findMatchingMacro(for transcript: String, in macros: [PrecomputedMacro]) -> VoiceMacro? {
        let normalizedTranscript = normalize(transcript)
        guard !normalizedTranscript.isEmpty else { return nil }

        return macros.first {
            normalizedTranscript == $0.normalizedCommand
        }?.original
    }

    private enum TranscriptProcessingOutcome {
        case nothingHeard
        case voiceMacro(command: String)
        case cleanedUp

        func statusMessage(isRetry: Bool = false) -> String {
            switch self {
            case .nothingHeard:
                return "Nothing heard"
            case .voiceMacro(let command):
                return "Voice macro used: \(command)"
            case .cleanedUp:
                return isRetry ? "Transcribed and cleaned up (retried)" : "Transcribed and cleaned up"
            }
        }
    }

    /// Fixed-rule cleanup of the Whisper text. A voice macro wins when the
    /// whole dictation (before or after cleanup) matches its command. Pure:
    /// `macros` is a copy taken on the main thread, so changing macros in
    /// Settings while this runs in the background cannot race it.
    private static func processTranscript(
        _ rawTranscript: String,
        macros: [PrecomputedMacro]
    ) -> (finalTranscript: String, outcome: TranscriptProcessingOutcome) {
        let trimmedRawTranscript = rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRawTranscript.isEmpty else {
            return ("", .nothingHeard)
        }

        let cleaned = SpokenEmoji.apply(RuleCleanup.clean(trimmedRawTranscript))
        if let macro = findMatchingMacro(for: trimmedRawTranscript, in: macros)
            ?? findMatchingMacro(for: cleaned, in: macros) {
            os_log(.info, log: recordingLog, "Voice macro triggered")
            return (macro.payload, .voiceMacro(command: macro.command))
        }
        return (cleaned, cleaned.isEmpty ? .nothingHeard : .cleanedUp)
    }

    /// What the steps after Whisper made of a transcript.
    private struct FinishedText {
        let finalTranscript: String
        /// What Jott types with Polish off, when Polish changed the text.
        var ruleText: String? = nil
        let outcome: TranscriptProcessingOutcome
        /// The fixed rules, the Replacements and Style (not Polish).
        let rulesMs: Double
        /// Polish's note for the timings line; nil when it did not run.
        let polish: String?
        /// The kind of app and Style for the timings line, e.g. "personal casual".
        let style: String?
        /// The user asked for a message and none could be written: nothing
        /// is typed and the pill says so.
        var notComposed = false
    }

    /// Everything after Whisper, the same for a dictation and for Retry:
    /// the rules (or a voice macro, typed as written), the Dictionary's
    /// replacements, Polish when it is on, Style for the kind of app and,
    /// for a messaging app with a learned texting style, that style's
    /// switches (`StyleStep`). Runs off the main thread; every setting is a
    /// copy taken on it. Never waits for Polish past its deadline, counted
    /// from when Polish starts.
    private static func finishTranscript(
        _ transcript: String,
        macros: [PrecomputedMacro],
        targetApp: DictationTargetApp?,
        styles: [AppKind: DictationStyle],
        vocabulary: String,
        replacements: [DictionaryReplacement],
        polishRequest: PolishEngine.Request?,
        textingStyle: any PersonalStyleProviding,
        pastWriting: [PastWriting.Candidate] = []
    ) async -> FinishedText {
        let rulesStart = DispatchTime.now()
        let cleaned = processTranscript(transcript, macros: macros)
        let rulesMs = DictationTimings.milliseconds(since: rulesStart)
        guard case .cleanedUp = cleaned.outcome else {
            return FinishedText(finalTranscript: cleaned.finalTranscript, outcome: cleaned.outcome,
                                rulesMs: rulesMs, polish: nil, style: nil)
        }
        let kind = AppKindTable.kind(forBundleIdentifier: targetApp?.bundleIdentifier)
        // The texting style, asked once per dictation (nil unless a messaging
        // app and a style is learned): its switches, and, with Polish on, its
        // register and (for a request for a message) the user's own messages
        // most like this one. Polish also sees the names and terms the user
        // typed into this app before.
        var request = polishRequest
        let hint: PersonalStyleHint?
        if var context = request?.context {
            hint = addWriting(to: &context, kind: kind, dictation: cleaned.finalTranscript,
                              textingStyle: textingStyle, pastWriting: pastWriting, dictionary: request?.glossary ?? [])
            request?.context = context
        } else {
            hint = textingStyle.styleHint(for: kind, dictation: "")
        }
        let polished = await polish(cleaned, whisper: transcript, request: request, replacements: replacements, kind: kind)
        // Asked for a message and none was written: type nothing, never the request.
        if case .notComposed = polished?.result.outcome {
            return FinishedText(finalTranscript: "", outcome: cleaned.outcome, rulesMs: rulesMs,
                                polish: polished?.summary, style: nil, notComposed: true)
        }
        let styleStart = DispatchTime.now()
        // Polish's result already has the replacements in it (it was given
        // the replaced text) and says where they are now.
        let replaced = polished.map { ReplacementRules.Output(text: $0.result.text, protected: $0.result.protected) }
            ?? ReplacementRules.apply(replacements, to: cleaned.finalTranscript)
        // Style runs after Polish: it must see the final punctuation (the
        // model adds full stops that Casual then takes away, never the other
        // way round). The texting style can make it more casual, never less,
        // and its switches come last.
        let composed = polished?.result.outcome == .composed
        let styled = StyleStep.apply(replaced, kind: kind, chosen: styles[kind] ?? .formal, hint: hint,
                                     dictionary: JotVocabulary.words(in: vocabulary), composed: composed)
        // "Get my words back": the same steps without Polish's rewrite (not
        // for a message written on request, where the words were the request).
        let ruleText = (composed ? nil : polished).map { _ in
            StyleStep.apply(ReplacementRules.apply(replacements, to: cleaned.finalTranscript), kind: kind,
                            chosen: styles[kind] ?? .formal, hint: hint,
                            dictionary: JotVocabulary.words(in: vocabulary)).text
        }.flatMap { $0 == styled.text ? nil : $0 }
        return FinishedText(finalTranscript: styled.text, ruleText: ruleText, outcome: cleaned.outcome,
                            rulesMs: rulesMs + DictationTimings.milliseconds(since: styleStart),
                            polish: polished?.summary, style: styled.note)
    }

    /// How the user writes in this place, for Polish's context, and the
    /// texting style's hint (nil unless a messaging app with a learned
    /// style). Known before the user speaks: the texting style's one-line
    /// register and the names and terms typed into this app before
    /// (`PastWriting.terms`). Only when the dictation may be a request for a
    /// message (`PolishStep.mayCompose`): messages the user wrote before, as
    /// a reference for its tone (the texting style's examples most like it,
    /// or the texts typed into this app before most like it). `dictation`
    /// nil is key-down, before Whisper.
    nonisolated private static func addWriting(
        to context: inout PolishPrompt.Context,
        kind: AppKind,
        dictation: String?,
        textingStyle: any PersonalStyleProviding,
        pastWriting: [PastWriting.Candidate],
        dictionary: [String]
    ) -> PersonalStyleHint? {
        let composing = dictation.map { PolishStep.mayCompose(in: kind, $0) } ?? false
        let hint = textingStyle.styleHint(for: kind, dictation: composing ? dictation ?? "" : "")
        context.register = hint?.register ?? ""
        context.terms = PastWriting.terms(in: pastWriting.map(\.text), excluding: dictionary)
        if composing, let dictation {
            context.reference = hint?.examples ?? PastWritingLibrary.shared.examples(for: dictation, from: pastWriting)
        }
        return hint
    }

    /// The optional Polish step, between the replacements and Style: the
    /// model rewrites the replaced text and the guard refuses a broken reply
    /// (`PolishStep.finish`). Nil when Polish is off
    /// or has no model, or for a voice macro or "nothing heard": then nothing
    /// differs from a Jott without Polish. Otherwise the result is the rewrite
    /// or, when it is refused or late, the replaced text unchanged, with a
    /// note for the timings line. Never waits past the deadline.
    private static func polish(
        _ processed: (finalTranscript: String, outcome: TranscriptProcessingOutcome),
        whisper: String,
        request: PolishEngine.Request?,
        replacements: [DictionaryReplacement],
        kind: AppKind
    ) async -> (result: PolishStep.Result, summary: String)? {
        guard var request, case .cleanedUp = processed.outcome else { return nil }
        // The model reads Whisper's text; a refusal, a late or a failed
        // model types the rules' text (`PolishStep.modelInput`).
        let ruled = ReplacementRules.apply(replacements, to: processed.finalTranscript)
        let replaced = PolishStep.replacedInput(whisper: whisper, ruled: ruled, replacements: replacements)
        let input = replaced.text
        let characters = Array(input)
        let protectedTexts = replaced.protected.map { String(characters[$0]) }
        let started = DispatchTime.now()
        let words = PolishText.words(input).count
        let composes = PolishStep.composes(in: kind)
        var seconds = PolishStep.deadline(words: words, large: request.isLarge)
        // A message the user asks for ("respond") is written, not copied, so
        // it has its own, longer budget once the reply shows it is one; only
        // for words code judged to be a request (`PolishStep.mayCompose`).
        var composeSeconds = PolishStep.mayCompose(in: kind, input)
            ? PolishStep.composeDeadline(words: words, large: request.isLarge) : nil
        #if JOT_ACCEPTANCE
        if let forced = PolishController.acceptanceDeadlineValue { seconds = forced; composeSeconds = nil }
        #endif
        // Polish's own budget, from when it starts: Whisper's time on a long
        // or pause-heavy recording must not use it up (113 s of audio once
        // left Polish 0.7 s of a 3.2 s budget, and nothing was fixed).
        let deadline = started + seconds
        // A spoken list ("one, … two, …"), found by code: the model is told
        // how many items, and a reply without the list is asked for once
        // more, then written as a list by code (`PolishStep.finish`).
        let list = PolishLists.forTranscript(input)
        request.context.format = list.map { PolishLists.note($0) } ?? ""
        var answer = await PolishEngine.shared.reply(to: input, request, deadline: deadline,
                                                     composeDeadline: composeSeconds.map { started + $0 })
        if let list, case .text(let first) = answer, PolishLists.needsAnotherTry(list, reply: first), DispatchTime.now() < deadline {
            var again = request
            again.context.format = PolishLists.note(list, again: true)
            if case .text(let second) = await PolishEngine.shared.reply(to: input, again, deadline: deadline),
               !PolishLists.needsAnotherTry(list, reply: second) {
                answer = .text(second)
            }
        }
        let result: PolishStep.Result
        switch answer {
        case .text(let reply):
            result = PolishStep.finish(input: input, reply: reply, protectedTexts: protectedTexts,
                                       inputProtected: replaced.protected, keepsCode: request.keepsCode,
                                       dictionary: request.glossary, chat: PolishStep.isChat(kind), composes: composes,
                                       fallback: ruled, list: list)
        case .partial(let reply, let polished, let of):
            result = PolishStep.finish(input: input, reply: reply, protectedTexts: protectedTexts,
                                       inputProtected: replaced.protected, keepsCode: request.keepsCode,
                                       dictionary: request.glossary, chat: PolishStep.isChat(kind), fallback: ruled,
                                       pieces: (polished, of))
        case .skipped(let why):
            result = PolishStep.withoutReply(why, ruled: ruled, composing: false, composes: composes)
        case .unfinishedMessage(let why):
            result = PolishStep.withoutReply(why, ruled: ruled, composing: true, composes: composes)
        }
        let milliseconds = DictationTimings.milliseconds(since: started)
        if case .fellBack(let why) = result.outcome {
            os_log(.info, log: recordingLog, "polish fell back: %{public}@", why.rawValue)
        }
        if case .notComposed(let why) = result.outcome {
            os_log(.info, log: recordingLog, "polish could not write a reply: %{public}@", why)
        }
        #if JOT_ACCEPTANCE
        JotAcceptance.log("polish", ["outcome": PolishStep.summary(result.outcome, milliseconds: milliseconds)])
        #endif
        return (result, PolishStep.summary(result.outcome, milliseconds: milliseconds))
    }

    /// What a finished transcription hands back to the main thread.
    private struct DictationResult {
        let parsedTranscript: TranscriptCommandParsingResult
        let finalTranscript: String
        /// The rule-cleaned text when Polish changed it (`FinishedText.ruleText`).
        var ruleText: String? = nil
        let status: String
        let timings: DictationTimings
        /// The screen's names that reached Whisper's prompt (memory only).
        var screenWords: [String] = []
        /// Every name found on screen, so one that starts the text keeps its
        /// capital mid-sentence (memory only, gone once pasted).
        var screenNames: [String] = []
        /// A message the user asked for could not be written (`FinishedText.notComposed`).
        var notComposed = false
    }

    private static let microphoneDisconnectedNotice = "Microphone disconnected."

    /// Record, then on-device Whisper, then rule cleanup, then history, then paste.
    ///
    /// Every dictation gets an ID from `dictationOwnership` when recording
    /// stops. Whatever arrives later for it (the recorder's file, the result,
    /// an error, a cancellation) only touches `isTranscribing`, the task, the
    /// critical activity and the pill while it still owns them; Esc abandons
    /// ownership at once, so a late result from a cancelled dictation can
    /// never clear, paste over or end the next one.
    private func stopAndTranscribe() {
        let dictation = enterTranscribingState()
        audioRecorder.stopRecording { [weak self] fileURL in
            self?.transcribeRecording(
                at: fileURL,
                dictationID: dictation.id,
                targetApp: dictation.targetApp,
                screen: dictation.screen,
                microphoneDisconnected: false
            )
        }
    }

    /// The frontmost app, by name and bundle identifier only (no permission
    /// needed); nil when it is this app. Nothing about its windows is read.
    private static func frontmostTargetApp() -> DictationTargetApp? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return DictationTargetApp.resolve(
            name: app.localizedName,
            bundleIdentifier: app.bundleIdentifier,
            processIdentifier: app.processIdentifier,
            ownProcessIdentifier: ProcessInfo.processInfo.processIdentifier,
            ownBundleIdentifier: Bundle.main.bundleIdentifier
        )
    }

    /// The texts Jott typed into this app before, newest first, for Polish's
    /// "what they wrote here before" (`PastWriting`). Only what History
    /// still keeps; never a voice macro's text, an error or "Nothing heard".
    private func pastWritingCandidates(for bundleIdentifier: String?, excluding excluded: UUID? = nil) -> [PastWriting.Candidate] {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return [] }
        return pipelineHistory.lazy
            .filter { $0.id != excluded && $0.targetApp?.bundleIdentifier == bundleIdentifier
                && $0.status.hasPrefix(TranscriptProcessingOutcome.cleanedUp.statusMessage()) }
            .prefix(PastWriting.maxCandidates)
            .map { PastWriting.Candidate(id: $0.id.uuidString, text: $0.cleanedTranscript) }
    }

    /// Leaves recording for transcribing and makes a new dictation the owner.
    /// The dictation takes the app captured when recording started.
    private func enterTranscribingState()
        -> (id: UInt64, targetApp: DictationTargetApp?, screen: ScreenContextReader.Capture?) {
        cancelPendingShortcutStart()
        cancelRecordingInitializationTimer()
        endRecordingSession()
        activeRecordingTriggerMode = nil
        audioRecorder.onRecordingReady = nil
        audioRecorder.onRecordingFailure = nil
        audioRecorder.onRecordingInterrupted = nil
        audioLevelCancellable?.cancel()
        audioLevelCancellable = nil
        isRecording = false
        restoreAudioInterruptionIfNeeded()
        isTranscribing = true
        statusText = "Preparing audio..."
        errorMessage = nil
        // The app the user finished speaking in, at this moment (people hold
        // the key, start talking and then click into the field): the style is
        // chosen for it, and the text is typed only into it.
        let targetApp = Self.frontmostTargetApp()
        let targetProcess = NSWorkspace.shared.frontmostApplication?.processIdentifier
        #if JOT_ACCEPTANCE
        JotAcceptance.log("recording_stopped", [
            "target": targetApp?.bundleIdentifier ?? Bundle.main.bundleIdentifier ?? ""])
        #endif
        // The screen read when recording started, only if the same app is
        // still in front: another app's conversation says nothing about this text.
        let screen = recordingScreenCapture.flatMap { $0.processIdentifier == targetProcess ? $0 : nil }
        playAlertSound(named: "Pop")
        overlayManager.showTranscribing()
        recordingTargetApp = nil
        recordingScreenCapture = nil
        let id = dictationOwnership.begin()
        dictationTargetProcess[id] = targetProcess
        // Its place in line: results are delivered in the order dictations stop.
        deliveryQueue.expect(id)
        return (id, targetApp, screen)
    }

    /// The current recording's shortcut session is over: reset the
    /// controller, but only if that session is still its current one.
    private func endRecordingSession() {
        if let recordingSession { shortcutSessionController.reset(ifSession: recordingSession) }
        recordingSession = nil
    }

    /// Main thread. `fileURL` is the recorder's temporary WAV, nil when
    /// nothing was recorded.
    private func transcribeRecording(
        at fileURL: URL?,
        dictationID: UInt64,
        targetApp: DictationTargetApp?,
        screen: ScreenContextReader.Capture? = nil,
        microphoneDisconnected: Bool
    ) {
        guard dictationOwnership.owns(dictationID) else {
            // Cancelled while the recorder was finishing: drop this file only.
            if let fileURL { audioRecorder.discardRecording(at: fileURL) }
            refreshAvailableMicrophonesIfNeeded()
            return
        }
        guard let fileURL else {
            dictationTargetProcess[dictationID] = nil
            endDictation(dictationID)
            statusText = "Error"
            if microphoneDisconnected {
                errorMessage = Self.microphoneDisconnectedNotice
                deliveryQueue.resolve(dictationID, .notice(Self.microphoneDisconnectedNotice))
            } else {
                errorMessage = "No audio recorded"
                deliveryQueue.resolve(dictationID, .nothing)
            }
            pumpDelivery()
            return
        }

        // The saved copy is what gets transcribed and kept. Without one (disk
        // full), transcribe the temporary file and delete it afterwards.
        let savedAudioFile = Self.saveAudioFile(from: fileURL)
        let temporaryFile: URL?
        if savedAudioFile != nil {
            audioRecorder.discardRecording(at: fileURL)
            temporaryFile = nil
        } else {
            temporaryFile = fileURL
        }
        let transcriptionFileURL = savedAudioFile?.fileURL ?? fileURL
        transcribingAudioFileNames[dictationID] = savedAudioFile?.fileName
        // A dictation that ends while the model is still loading waits for it.
        statusText = speechEngineState == .loading ? "Loading the speech model..." : "Transcribing..."

        // Settings are read here, on the main thread; the background work
        // below only sees these copies.
        let vocabulary = customVocabulary
        let replacements = replacements
        let promptVocabulary = ReplacementRules.promptVocabulary(dictionary: vocabulary, replacements: replacements)
        let pressEnterEnabled = isPressEnterVoiceCommandEnabled
        let macros = precomputedMacros
        let styles = dictationStyles
        let historyGeneration = historyClearGeneration
        // Polish: nil when it is off or has no model, so the text goes
        // through exactly as it did before Polish existed. Its deadline
        // counts from here, when the recording was handed over.
        let polishGlossary = JotVocabulary.words(in: vocabulary)
        let polishRequest = MainActor.assumeIsolated {
            PolishController.shared.request(glossary: polishGlossary, bundleIdentifier: targetApp?.bundleIdentifier,
                                            appName: targetApp?.name)
        }
        let pastWriting = polishRequest == nil ? [] : pastWritingCandidates(for: targetApp?.bundleIdentifier)
        // The texting style answers off the main thread, once the text is known.
        let textingStyle = PersonalStyleLibrary.shared

        transcriptionTasks[dictationID] = Task {
            let result: Result<DictationResult, Error>
            do {
                // What was on screen, for this dictation only: names go to
                // Whisper's prompt after the Dictionary's, and with the
                // conversation to Polish. History keeps `promptVocabulary`,
                // never these.
                var polishRequest = polishRequest
                let screenContext = await screen?.context()
                let screenTerms = screenContext.map {
                    ScreenContextTerms.terms(in: $0, excluding: JotVocabulary.words(in: vocabulary))
                } ?? []
                if let screenContext {
                    polishRequest?.context.screen = ScreenContextPrompt.hint(from: screenContext, names: screenTerms)
                }
                let transcription = try await LocalWhisperEngine.shared.transcribe(
                    fileURL: transcriptionFileURL,
                    vocabulary: ScreenContextTerms.whisperVocabulary(dictionary: promptVocabulary,
                                                                     screenTerms: screenTerms)
                )
                try Task.checkCancellation()
                let parsedTranscript = Self.parseTranscriptCommands(
                    from: transcription.text,
                    pressEnterCommandEnabled: pressEnterEnabled
                )
                let finished = await Self.finishTranscript(
                    parsedTranscript.transcript,
                    macros: macros,
                    targetApp: targetApp,
                    styles: styles,
                    vocabulary: vocabulary,
                    replacements: replacements,
                    polishRequest: polishRequest,
                    textingStyle: textingStyle,
                    pastWriting: pastWriting
                )
                try Task.checkCancellation()
                // "rules" stays the fixed rules, replacements and Style, as before Polish.
                var timings = DictationTimings(transcription: transcription, rulesMs: finished.rulesMs)
                timings.polish = finished.polish
                timings.style = finished.style
                result = .success(DictationResult(
                    parsedTranscript: parsedTranscript,
                    finalTranscript: finished.finalTranscript.trimmingCharacters(in: .whitespacesAndNewlines),
                    ruleText: finished.ruleText?.trimmingCharacters(in: .whitespacesAndNewlines),
                    status: Self.statusMessage(for: finished.outcome, parsedTranscript: parsedTranscript),
                    timings: timings,
                    screenWords: ScreenContextTerms.promptedScreenTerms(dictionary: promptVocabulary,
                                                                        screenTerms: screenTerms),
                    screenNames: screenTerms,
                    notComposed: finished.notComposed
                ))
            } catch {
                result = .failure(error)
            }

            await MainActor.run {
                if let temporaryFile {
                    self.audioRecorder.discardRecording(at: temporaryFile)
                }
                self.completeDictation(
                    dictationID,
                    result: result,
                    audioFile: savedAudioFile,
                    vocabulary: promptVocabulary,
                    targetApp: targetApp,
                    historyGeneration: historyGeneration,
                    microphoneDisconnected: microphoneDisconnected
                )
            }
        }
    }

    /// Ends `dictationID` if it still owns the shared state. Returns false,
    /// touching nothing, for a dictation that was cancelled.
    @discardableResult
    private func endDictation(_ dictationID: UInt64) -> Bool {
        guard dictationOwnership.finish(dictationID) else { return false }
        transcriptionTasks[dictationID] = nil
        transcribingAudioFileNames[dictationID] = nil
        isTranscribing = !dictationOwnership.isEmpty
        if !isRecording && !isTranscribing { endCriticalDictationActivity() }
        refreshAvailableMicrophonesIfNeeded()
        return true
    }

    /// Main thread: history first, then paste.
    private func completeDictation(
        _ dictationID: UInt64,
        result: Result<DictationResult, Error>,
        audioFile: SavedAudioFile?,
        vocabulary: String,
        targetApp: DictationTargetApp?,
        historyGeneration: Int,
        microphoneDisconnected: Bool
    ) {
        // A cancelled dictation already went back to rest and deleted its audio.
        let targetProcess = dictationTargetProcess.removeValue(forKey: dictationID)
        guard endDictation(dictationID) else { return }
        // Whatever happens below, this dictation's turn in line resolves.
        defer { pumpDelivery() }

        // "Delete All History" while this was transcribing: do not bring it back.
        let keepsHistory = historyGeneration == historyClearGeneration
        if !keepsHistory, let audioFile {
            Self.deleteAudioFile(audioFile.fileName)
        }
        let historyAudioFileName = keepsHistory ? audioFile?.fileName : nil

        let dictation: DictationResult
        switch result {
        case .success(let value):
            dictation = value
        case .failure(let error) where error is CancellationError:
            // Cancelled without Esc (the app is quitting): back to rest.
            if let audioFile {
                Self.deleteAudioFile(audioFile.fileName)
            }
            statusText = "Cancelled"
            deliveryQueue.resolve(dictationID, .nothing)
            scheduleReadyStatusReset(after: 2, matching: ["Cancelled"])
            return
        case .failure(let error):
            let message = microphoneDisconnected
                ? "\(Self.microphoneDisconnectedNotice) \(error.localizedDescription)"
                : error.localizedDescription
            errorMessage = message
            statusText = "Error"
            if overlayManager.islandEnabled {
                // The island says it calmly, with Retry on the kept audio.
                deliveryQueue.resolve(dictationID, .nothing)
                overlayManager.showIslandPeek(microphoneDisconnected ? .micLost
                                              : .notCaught(retry: historyAudioFileName != nil))
            } else {
                deliveryQueue.resolve(dictationID, .notice(message))
            }
            if keepsHistory {
                // The recording's length, so the window can offer Retry on it.
                let length = audioFile.flatMap { WhisperAudio.durationSeconds(of: $0.fileURL) }
                recordPipelineHistoryEntry(
                    rawTranscript: "",
                    cleanedTranscript: "",
                    status: "Error: \(error.localizedDescription)",
                    timings: nil,
                    timingsLine: length.map { String(format: "audio %.2f s", $0) },
                    vocabulary: vocabulary,
                    audioFileName: historyAudioFileName,
                    targetApp: targetApp
                )
            }
            return
        }

        let finalTranscript = dictation.finalTranscript
        let shouldPressEnterAfterPaste = dictation.parsedTranscript.shouldPressEnterAfterPaste
        if microphoneDisconnected {
            errorMessage = Self.microphoneDisconnectedNotice
        }

        // Written before anything is pasted, while the audio file is certainly
        // still there, so "Delete All History" cannot remove audio for a row
        // that is written afterwards. The paste time is added once known.
        let historyEntry = keepsHistory
            ? recordPipelineHistoryEntry(
                rawTranscript: dictation.parsedTranscript.transcript,
                cleanedTranscript: finalTranscript,
                status: dictation.status,
                timings: dictation.timings,
                vocabulary: vocabulary,
                audioFileName: historyAudioFileName,
                targetApp: targetApp,
                screenWords: dictation.screenWords
            )
            : nil

        if finalTranscript.isEmpty, dictation.notComposed {
            // Asked for a message and none was written: nothing is typed, and the pill says so.
            statusText = PolishStep.notComposedNotice
            deliveryQueue.resolve(dictationID, .notice(PolishStep.notComposedNotice))
            scheduleReadyStatusReset(after: 3, matching: [PolishStep.notComposedNotice])
            return
        }
        if finalTranscript.isEmpty {
            let status = shouldPressEnterAfterPaste ? "Pressed Enter" : "Nothing to transcribe"
            statusText = status
            if shouldPressEnterAfterPaste {
                deliveryQueue.resolve(dictationID, .pressEnter(targetProcess: targetProcess))
            } else if microphoneDisconnected {
                deliveryQueue.resolve(dictationID, .notice(Self.microphoneDisconnectedNotice))
            } else {
                deliveryQueue.resolve(dictationID, .nothing)
                if overlayManager.islandEnabled {
                    overlayManager.showIslandPeek(.notCaught(retry: historyAudioFileName != nil))
                }
            }
            scheduleReadyStatusReset(after: 3, matching: [status])
            return
        }

        deliveryQueue.resolve(dictationID, .text(TextDelivery(
            text: finalTranscript, ruleText: dictation.ruleText.flatMap { $0.isEmpty ? nil : $0 },
            bundleIdentifier: targetApp?.bundleIdentifier,
            keptWords: PasteNames.words(in: JotVocabulary.words(in: customVocabulary) + dictation.screenNames),
            pressEnter: shouldPressEnterAfterPaste, historyEntry: historyEntry,
            targetProcess: targetProcess, timings: dictation.timings, microphoneDisconnected: microphoneDisconnected)))
    }

    @discardableResult
    private func recordPipelineHistoryEntry(
        rawTranscript: String,
        cleanedTranscript: String,
        status: String,
        timings: DictationTimings?,
        timingsLine: String? = nil,
        vocabulary: String,
        audioFileName: String?,
        targetApp: DictationTargetApp?,
        screenWords: [String] = []
    ) -> PipelineHistoryItem? {
        if let timings {
            // Milliseconds only; never transcript text.
            os_log(.info, log: recordingLog, "dictation timings: %{public}@", timings.summary)
        }
        let newEntry = PipelineHistoryItem(
            timestamp: Date(),
            rawTranscript: rawTranscript,
            cleanedTranscript: cleanedTranscript,
            status: status,
            timings: timings?.summary ?? timingsLine ?? "",
            customVocabulary: vocabulary,
            audioFileName: audioFileName,
            targetApp: targetApp
        )
        #if JOT_ACCEPTANCE
        let historyStart = DispatchTime.now()
        defer { JotAcceptance.log("history_ms", ["op": "write", "ms": DictationTimings.milliseconds(since: historyStart)]) }
        #endif
        do {
            let removedAudioFileNames = try pipelineHistoryStore.append(newEntry, maxCount: maxPipelineHistoryCount)
            for audioFileName in removedAudioFileNames {
                Self.deleteAudioFile(audioFileName)
            }
            let released = Self.releaseOldAudio(store: pipelineHistoryStore)
            // The list in memory follows the store without reading it all back.
            var items = [newEntry] + (released.isEmpty ? pipelineHistory
                : pipelineHistory.map { released.contains($0.id) ? Self.withoutAudio($0) : $0 })
            if items.count > maxPipelineHistoryCount { items.removeLast(items.count - maxPipelineHistoryCount) }
            // Before the list is published, so the row arrives with its names.
            if !screenWords.isEmpty { sessionScreenWords[newEntry.id] = screenWords }
            pipelineHistory = items
            return newEntry
        } catch {
            errorMessage = "Unable to save run history entry: \(error.localizedDescription)"
            return nil
        }
    }

    /// Adds the paste time to a row written before the paste. Does nothing if
    /// the row was deleted in between (the store never re-inserts on update).
    private func updatePipelineHistoryTimings(_ entry: PipelineHistoryItem, timings: DictationTimings) {
        os_log(.info, log: recordingLog, "dictation timings: %{public}@", timings.summary)
        #if JOT_ACCEPTANCE
        let historyStart = DispatchTime.now()
        defer { JotAcceptance.log("history_ms", ["op": "paste-time", "ms": DictationTimings.milliseconds(since: historyStart)]) }
        #endif
        // From the row as it is now: its recording may have been released
        // since it was written, and must not come back as a dangling name.
        guard let current = pipelineHistory.first(where: { $0.id == entry.id }) else { return }
        let updated = PipelineHistoryItem(
            id: current.id,
            timestamp: current.timestamp,
            rawTranscript: current.rawTranscript,
            cleanedTranscript: current.cleanedTranscript,
            status: current.status,
            timings: timings.summary,
            customVocabulary: current.customVocabulary,
            audioFileName: current.audioFileName,
            targetApp: current.targetApp
        )
        do {
            try pipelineHistoryStore.update(updated)
            if let index = pipelineHistory.firstIndex(where: { $0.id == updated.id }) {
                pipelineHistory[index] = updated
            }
        } catch {
            os_log(.error, log: recordingLog, "could not add paste timing to run history: %{public}@", error.localizedDescription)
        }
    }

    private func pasteAtCursor() {
        let source = CGEventSource(stateID: .hidSystemState)
        let vKeyCode = keyCodeForCharacter("v") ?? 9

        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true)
        keyDown?.flags = .maskCommand
        JotSyntheticEvent.mark(keyDown)
        keyDown?.post(tap: .cgSessionEventTap)

        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false)
        keyUp?.flags = .maskCommand
        JotSyntheticEvent.mark(keyUp)
        keyUp?.post(tap: .cgSessionEventTap)
    }

    func keyCodeForCharacter(_ character: String) -> CGKeyCode? {
        guard let char = character.lowercased().utf16.first else { return nil }
        let source = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        guard let layoutDataRef = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let layoutData = unsafeBitCast(layoutDataRef, to: CFData.self) as Data
        return layoutData.withUnsafeBytes { (ptr: UnsafeRawBufferPointer) -> CGKeyCode? in
            guard let layout = ptr.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else {
                return nil
            }
            for keyCode in UInt16(0)..<UInt16(128) {
                var chars = [UniChar](repeating: 0, count: 4)
                var charCount = 0
                var deadKeyState: UInt32 = 0
                let status = UCKeyTranslate(
                    layout, keyCode, UInt16(kUCKeyActionDisplay), 0,
                    UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                    &deadKeyState, 4, &charCount, &chars
                )
                if status == noErr, charCount > 0, chars[0] == char {
                    return CGKeyCode(keyCode)
                }
            }
            return nil
        }
    }

    /// The island: when nothing in the app had a text field, the ⌘V went
    /// nowhere. The words stay on the clipboard (not restored) and the pill
    /// says "Copied · ⌘V" (never the words).
    private func noteIfNothingTookTheText(_ item: TextDelivery, process: pid_t?) {
        guard overlayManager.islandEnabled, let process, !item.pressEnter else { return }
        ScreenContextReader.shared.focusedFieldKind(pid: process, bundleIdentifier: item.bundleIdentifier) {
            [weak self] kind in
            guard let self, kind == .none else { return }
            if self.clipboardPlan != nil {
                _ = self.clipboardPlan?.addClipboardOnly(item.text)
            } else {
                self.writeToClipboard(item.text)
            }
            self.overlayManager.showIslandPeek(.copied)
        }
    }

    private func pressEnter() {
        let source = CGEventSource(stateID: .hidSystemState)

        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: true)
        JotSyntheticEvent.mark(keyDown)
        keyDown?.post(tap: .cgSessionEventTap)

        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: false)
        JotSyntheticEvent.mark(keyUp)
        keyUp?.post(tap: .cgSessionEventTap)
    }

    // MARK: - Delivery

    /// Hands out the next result in line, one at a time. Main thread. Called
    /// whenever a result arrives, a delivery ends, or dictations are cancelled.
    private func pumpDelivery() {
        guard let next = deliveryQueue.next() else {
            syncPill()
            return
        }
        switch next.item {
        case .nothing:
            finishDelivery(next.id)
        case .notice(let message):
            pendingNotices.append(message)
            finishDelivery(next.id)
        case .pressEnter(let targetProcess):
            performAfterShortcutReleased { [weak self] in
                guard let self else { return }
                // Return only into the app the dictation was for.
                if targetProcess == nil || NSWorkspace.shared.frontmostApplication?.processIdentifier == targetProcess {
                    self.pressEnter()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + self.clipboardSettleDelay) {
                    self.finishDelivery(next.id)
                }
            }
        case .text(let item):
            beginClipboardPlan()
            statusText = "Pasting..."
            let started = DispatchTime.now()
            // The clipboard is written only now, at this item's paste, once
            // the shortcut keys are up (or after at most ~600 ms), and after
            // a look at the characters around the cursor (at most 80 ms) so
            // the text joins what is there. A terminal is never read.
            performAfterShortcutReleased { [weak self] in
                guard let self else { return }
                let deliver = { (edges: CursorEdges?) in self.deliverText(item, id: next.id, edges: edges, started: started) }
                guard let process = item.targetProcess ?? NSWorkspace.shared.frontmostApplication?.processIdentifier,
                      !AppKindTable.isTerminal(item.bundleIdentifier)
                else { return deliver(nil) }
                ScreenContextReader.shared.readCursorEdges(pid: process, bundleIdentifier: item.bundleIdentifier,
                                                           completion: deliver)
            }
        }
    }

    /// Types one text (or leaves it on the clipboard when it cannot reach its
    /// app), shaped for where it lands (`PreparedPaste`). Main thread.
    private func deliverText(_ item: TextDelivery, id: UInt64, edges: CursorEdges?, started: DispatchTime) {
        let accessibilityTrusted = AXIsProcessTrusted()
        let frontmostProcess = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let delivery = PasteDelivery.decide(
            accessibilityTrusted: accessibilityTrusted,
            secureInputEnabled: IsSecureEventInputEnabled(),
            targetProcess: item.targetProcess,
            frontmostProcess: frontmostProcess
        )
        #if JOT_ACCEPTANCE
        JotAcceptance.log(delivery == .paste ? "pasted" : "clipboard_only", [
            "text": item.text,
            "frontmost": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""])
        #endif
        // What "Paste last dictation" pastes: the latest text delivered, as dictated.
        lastTranscript = item.text
        notePossibleUserCopy()
        var settle = clipboardSettleDelay
        switch delivery {
        case .paste:
            let prepared = PreparedPaste.prepare(item.text, bundleIdentifier: item.bundleIdentifier, edges: edges) {
                item.keptWords.contains($0) || PasteNames.isName($0, in: item.text)
            }
            writeToClipboard(prepared.plain, html: prepared.html, shaped: true)
            pasteAtCursor()
            noteIfNothingTookTheText(item, process: frontmostProcess)
            undoRecovery.pasted(ruleText: item.ruleText, at: ProcessInfo.processInfo.systemUptime,
                                process: frontmostProcess)
            holdHintPolicy.recordTypedDictation()
            if item.pressEnter {
                DispatchQueue.main.asyncAfter(deadline: .now() + pressEnterAfterPasteDelay) { [weak self] in
                    self?.pressEnter()
                }
                settle += pressEnterAfterPasteDelay
            }
            if item.microphoneDisconnected {
                pendingNotices.append("\(Self.microphoneDisconnectedNotice) What you said before was pasted.")
            }
            statusText = "Pasted at cursor."
        case .clipboardOnly(let reason):
            let why: String
            switch reason {
            case .secureInput: why = "secure input is on"
            case .targetChanged: why = "another app is in front"
            case .noAccessibility: why = "no Accessibility permission"
            }
            os_log(.info, log: recordingLog, "paste not sent (%{public}@); dictation left on the clipboard", why)
            if reason == .noAccessibility { hasAccessibility = accessibilityTrusted }
            undoRecovery.pasted(ruleText: nil, at: ProcessInfo.processInfo.systemUptime, process: nil)
            // Several in one burst are joined, not replaced; the joined
            // text is what the clipboard holds when the burst is over.
            let text = AppKindTable.isTerminal(item.bundleIdentifier) ? TerminalPaste.oneLine(item.text) : item.text
            let joined = clipboardPlan?.addClipboardOnly(text) ?? text
            writeToClipboard(joined)
            pendingNotices.append(item.microphoneDisconnected
                ? "\(Self.microphoneDisconnectedNotice) \(PasteDelivery.clipboardOnlyNotice)"
                : PasteDelivery.clipboardOnlyNotice)
            statusText = PasteDelivery.clipboardOnlyNotice
            settle = 0
        }
        if let entry = item.historyEntry, var timings = item.timings {
            timings.pasteMs = DictationTimings.milliseconds(since: started)
            updatePipelineHistoryTimings(entry, timings: timings)
        }
        scheduleReadyStatusReset(after: 3, matching: ["Pasted at cursor.", PasteDelivery.clipboardOnlyNotice])
        // The pill can go to rest now if nothing else is waiting.
        syncPill()
        DispatchQueue.main.asyncAfter(deadline: .now() + settle) { [weak self] in
            guard let self else { return }
            // A text that could only be copied must be on the clipboard
            // whenever the user may press ⌘V for it.
            if delivery == .paste, self.clipboardPlan?.restoresAfterEachPaste == true { self.putBackClipboardValue() }
            self.finishDelivery(id)
        }
    }

    /// One item is done (its paste has settled). The burst goes on only if
    /// the next item is ready now; otherwise the clipboard goes back at once
    /// and a later item starts a new burst (never holding Jott's text on the
    /// clipboard while a slow transcription runs).
    private func finishDelivery(_ id: UInt64) {
        deliveryQueue.finished(id)
        if !deliveryQueue.hasReadyItem { endClipboardPlan() }
        pumpDelivery()
    }

    private func beginClipboardPlan() {
        guard clipboardPlan == nil else { return }
        let pasteboard = NSPasteboard.general
        clipboardPlan = ClipboardPlan(
            snapshot: preserveClipboard ? PreservedPasteboardSnapshot(pasteboard: pasteboard) : nil,
            changeCount: pasteboard.changeCount)
    }

    /// Before Jott writes or restores: a copy the user made since Jott's last
    /// write becomes what the burst gives back.
    private func notePossibleUserCopy() {
        let pasteboard = NSPasteboard.general
        clipboardPlan?.noteUserCopy(changeCount: pasteboard.changeCount,
                                    currentText: pasteboard.string(forType: .string)) {
            PreservedPasteboardSnapshot(pasteboard: pasteboard)
        }
    }

    private func putBackClipboardValue() {
        guard let plan = clipboardPlan else { return }
        notePossibleUserCopy()
        guard let current = clipboardPlan, current.lastChangeCount == NSPasteboard.general.changeCount else { return }
        switch plan.value {
        case .text(let text):
            if case .text(let now) = current.value, now == text { writeToClipboard(text) }
        case .snapshot:
            break
        }
    }

    /// The burst is over: put its value back (the user's clipboard, their
    /// newer copy, or the text that could only be copied).
    private func endClipboardPlan() {
        guard clipboardPlan != nil else { return }
        let pasteboard = NSPasteboard.general
        let userCopied = clipboardPlan?.noteUserCopy(changeCount: pasteboard.changeCount,
                                                     currentText: pasteboard.string(forType: .string)) {
            PreservedPasteboardSnapshot(pasteboard: pasteboard)
        } ?? false
        let value = clipboardPlan?.value
        clipboardPlan = nil
        // The user's latest copy is already there.
        guard !userCopied, let value else { return }
        switch value {
        case .snapshot(let snapshot):
            guard let snapshot else { return }
            snapshot.restore(to: pasteboard)
        case .text(let text):
            if pasteboard.string(forType: .string) != text { writeToClipboard(text) }
        }
        #if JOT_ACCEPTANCE
        JotAcceptance.log("clipboard_restored")
        #endif
    }

    /// Puts one item's text on the clipboard (with `html` too, for an app
    /// that renders rich paste), marked transient for clipboard managers
    /// unless the user keeps dictations in their clipboard history. Text
    /// that is not `shaped` for its field gets what Jott always added: a space
    /// after sentence-ending punctuation (`PasteJoin.unread`).
    private func writeToClipboard(_ transcript: String, html: String? = nil, shaped: Bool = false) {
        let textToWrite = shaped ? transcript : PasteJoin.unread(transcript)
        let changeCount = PasteboardWriter.write(textToWrite, html: html, keepInHistory: keepDictationInClipboardHistory)
        clipboardPlan?.didWrite(textToWrite, changeCount: changeCount)
    }

    private func performAfterShortcutReleased(attempt: Int = 0, action: @escaping () -> Void) {
        let maxAttempts = 24
        if hotkeyManager.hasPressedShortcutInputs && attempt < maxAttempts {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { [weak self] in
                self?.performAfterShortcutReleased(attempt: attempt + 1, action: action)
            }
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + pasteAfterShortcutReleaseDelay) {
            action()
        }
    }

    // MARK: - The pill

    /// Sets the pill from the real state, after anything that ends, cancels
    /// or fails a recording or a delivery: a recording keeps its own look;
    /// dictations still transcribing or waiting in line show "processing";
    /// otherwise a waiting outcome (errors, "Copied...") is shown, or the
    /// pill goes back to rest (a card such as "Undo" stays).
    private func syncPill() {
        let busy = isTranscribing || deliveryQueue.hasWaitingItems
        var notice: String?
        // While an Undo offer is up, notices wait: its card must keep its button.
        if !isRecording, !busy, cancelledDictation.kept == nil, !awaitingCancelledRecording, !pendingNotices.isEmpty {
            var seen = Set<String>()
            notice = pendingNotices.filter { seen.insert($0).inserted }.joined(separator: " ")
            pendingNotices = []
        }
        overlayManager.settle(recording: isRecording, busy: busy, notice: notice)
        // The critical-activity hold also covers an item mid-delivery.
        if !isRecording && !busy && deliveryQueue.delivering == nil { endCriticalDictationActivity() }
    }

    private func cancelRecordingInitializationTimer() {
        recordingInitializationTimer?.cancel()
        recordingInitializationTimer = nil
    }

    private func scheduleReadyStatusReset(after delay: TimeInterval, matching statuses: Set<String>? = nil) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            if let statuses, !statuses.contains(self.statusText) {
                return
            }
            self.statusText = "Ready"
        }
    }

    /// True while a dictation is recording, transcribing, waiting to be
    /// delivered or being delivered. Read-only; the updater waits for false
    /// before it restarts the app to install an update.
    var isBusy: Bool {
        isRecording || isTranscribing || deliveryQueue.hasWaitingItems || deliveryQueue.delivering != nil
    }
}
