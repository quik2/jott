import AppKit
import ApplicationServices
import AVFoundation
import Combine
import CoreAudio
import Foundation
import Observation

// Adapters that plug the real app into the Jott window and setup
// (JotUI/Model/JotProtocols.swift). Each mirrors AppState's @Published
// values into @Observable storage so an open window updates live. The pure
// conversions live in JotBridgeCore.swift (unit-tested).

/// Combine delivers AppState's values on the main thread; these adapters are
/// main-actor isolated. One place to bridge the two.
private func onMain(_ body: @escaping @MainActor () -> Void) {
    if Thread.isMainThread {
        MainActor.assumeIsolated(body)
    } else {
        DispatchQueue.main.async { MainActor.assumeIsolated(body) }
    }
}

// MARK: - History

@MainActor @Observable
final class JotHistoryAdapter: HistoryStoring {
    private(set) var entries: [DictationEntry] = []
    /// This session's "From screen" names, from AppState's memory only.
    private(set) var screenWords: [DictationEntry.ID: [String]] = [:]
    @ObservationIgnored private let appState: AppState
    @ObservationIgnored private var cancellable: AnyCancellable?
    @ObservationIgnored private var screenWordsCancellable: AnyCancellable?

    /// Each row's entry, kept while the row is unchanged: history can hold
    /// thousands of rows and changes by one at a time, so only new or changed
    /// rows are mapped again (the mapping parses timings and counts words).
    @ObservationIgnored private var cache: [UUID: (item: PipelineHistoryItem, entry: DictationEntry?)] = [:]

    init(appState: AppState) {
        self.appState = appState
        entries = map(appState.pipelineHistory)
        cancellable = appState.$pipelineHistory.sink { [weak self] items in
            onMain {
                guard let self else { return }
                let mapped = self.map(items)
                self.entries = mapped
            }
        }
        screenWordsCancellable = appState.$sessionScreenWords.sink { [weak self] words in
            onMain { if self?.screenWords != words { self?.screenWords = words } }
        }
    }

    private func map(_ items: [PipelineHistoryItem]) -> [DictationEntry] {
        var next: [UUID: (item: PipelineHistoryItem, entry: DictationEntry?)] = [:]
        next.reserveCapacity(items.count)
        var out: [DictationEntry] = []
        out.reserveCapacity(items.count)
        for item in items {
            let entry: DictationEntry?
            // Rows with a recording are mapped every time: Retry depends on
            // the file still being there.
            if let cached = cache[item.id], item.audioFileName == nil, cached.item.audioFileName == nil,
               cached.item.status == item.status, cached.item.timings == item.timings,
               cached.item.cleanedTranscript == item.cleanedTranscript, cached.item.rawTranscript == item.rawTranscript {
                entry = cached.entry
            } else {
                entry = JotHistoryMapping.entry(from: item, audioExists: Self.audioExists)
            }
            next[item.id] = (item, entry)
            if let entry { out.append(entry) }
        }
        cache = next
        // AppState keeps history newest first; sort only if it is not.
        if zip(out, out.dropFirst()).allSatisfy({ $0.date >= $1.date }) { return out }
        return out.sorted { $0.date > $1.date }
    }

    /// Whether a row's recording is still on disk (retention deletes them).
    private nonisolated static func audioExists(_ fileName: String) -> Bool {
        FileManager.default.fileExists(atPath: AppState.audioStorageDirectory().appendingPathComponent(fileName).path)
    }

    func retry(_ id: DictationEntry.ID) async -> DictationRetryResult {
        await appState.retryHistoryEntry(id: id)
    }

    func delete(ids: Set<DictationEntry.ID>) {
        // Deletes the row and its audio file.
        for id in ids { appState.deleteHistoryEntry(id: id) }
    }

    func deleteAll() {
        appState.clearPipelineHistory()
    }
}

// MARK: - Dictionary (custom vocabulary, also Whisper's prompt)

@MainActor @Observable
final class JotDictionaryAdapter: DictionaryStoring {
    private(set) var words: [String] = []
    private(set) var replacements: [DictionaryReplacement] = []
    @ObservationIgnored private let appState: AppState
    @ObservationIgnored private var cancellables: [AnyCancellable] = []

    init(appState: AppState) {
        self.appState = appState
        words = JotVocabulary.words(in: appState.customVocabulary)
        replacements = appState.replacements
        cancellables = [
            appState.$customVocabulary.sink { [weak self] vocabulary in
                let parsed = JotVocabulary.words(in: vocabulary)
                onMain { self?.words = parsed }
            },
            appState.$replacements.sink { [weak self] list in onMain { self?.replacements = list } },
        ]
    }

    func addReplacement(heard: String, written: String, matchCase: Bool) -> ReplacementAddResult {
        let (list, result) = ReplacementRules.adding(heard: heard, written: written, matchCase: matchCase,
                                                     to: appState.replacements)
        if case .added = result { appState.replacements = list }
        return result
    }

    func removeReplacement(_ id: DictionaryReplacement.ID) {
        appState.replacements.removeAll { $0.id == id }
    }

    func add(_ word: String) -> DictionaryAddResult {
        let (vocabulary, result) = JotVocabulary.adding(word, to: appState.customVocabulary)
        if case .added = result { appState.customVocabulary = vocabulary }
        return result
    }

    func remove(_ word: String) {
        appState.customVocabulary = JotVocabulary.removing(word, from: appState.customVocabulary)
    }
}

// MARK: - Settings

@MainActor @Observable
final class JotSettingsAdapter: SettingsStoring {
    private(set) var shortcut: DictationShortcut = .fn
    private(set) var pasteLastShortcut: DictationShortcut?
    private(set) var handsFreeShortcut: DictationShortcut?
    private(set) var openShortcut = DictationShortcut(keys: ["\u{2303}", "\u{2325}", "J"], isHold: false)
    private var storedPressEnter = true
    private(set) var voiceMacros: [JotVoiceMacro] = []
    private(set) var microphones: [MicrophoneDevice] = []
    private(set) var systemDefaultMicrophoneName: String?
    private var storedMicrophoneID: String?
    private var storedSounds = true
    private var storedScreenContext = ScreenContextPolicy.isEnabled()
    private var storedOpenAtLogin = false
    private var storedRetention: HistoryKeep = .sevenDays
    private var storedStyles: [AppKind: DictationStyle] = [:]
    private var storedAppearance: JotWindowAppearance
    private var storedPillPosition: JotPillPosition

    let appVersion: String
    let speechModelCredit: String

    @ObservationIgnored private let appState: AppState
    @ObservationIgnored private var cancellables: [AnyCancellable] = []

    init(appState: AppState, bundle: Bundle = .main) {
        self.appState = appState
        // The two look settings live only here (AppState never needs them).
        // The accent is applied at once: the pill may draw before any window.
        let defaults = UserDefaults.standard
        storedAppearance = JotWindowAppearance(storageValue: defaults.string(forKey: JotLookKeys.windowAppearance))
        storedPillPosition = JotPillPosition(storageValue: defaults.string(forKey: FlowPillPosition.defaultsKey))
        JotAccentStore.shared.choice = JotAccentChoice(storageValue: defaults.string(forKey: JotLookKeys.accentColor))
        let short = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        appVersion = JotCredits.versionString(short: short, build: build)
        speechModelCredit = JotCredits.speechModelCredit(
            modelFileName: bundle.object(forInfoDictionaryKey: WhisperSettings.modelInfoKey) as? String)

        appState.refreshLaunchAtLoginStatus()
        cancellables = [
            appState.$holdShortcut.sink { [weak self] binding in
                let value = JotShortcutConversion.shortcut(from: binding)
                onMain { self?.shortcut = value }
            },
            appState.$copyAgainShortcut.sink { [weak self] binding in
                let value = JotShortcutConflict.pasteLastKeys(binding)
                onMain { self?.pasteLastShortcut = value }
            },
            appState.$openIslandShortcut.sink { [weak self] binding in
                guard let value = JotShortcutConflict.pasteLastKeys(binding) else { return }
                onMain { self?.openShortcut = value }
            },
            appState.$isPressEnterVoiceCommandEnabled.sink { [weak self] on in onMain { self?.storedPressEnter = on } },
            appState.$voiceMacros.sink { [weak self] list in
                let mapped = list.map { JotVoiceMacro(id: $0.id, command: $0.command, text: $0.payload) }
                onMain { self?.voiceMacros = mapped }
            },
            appState.$toggleShortcut.sink { [weak self] binding in
                // The same mapping: keycaps, or nil when it is off.
                let value = JotShortcutConflict.pasteLastKeys(binding)
                onMain { self?.handsFreeShortcut = value }
            },
            appState.$availableMicrophones.sink { [weak self] devices in
                let mapped = devices.map { d in
                    let link: MicrophoneDevice.Link = switch d.transport {
                    case .builtIn: .builtIn
                    case .bluetooth, .bluetoothLE: .bluetooth
                    case .usb: .usb
                    case .other: .other
                    }
                    return MicrophoneDevice(id: d.uid, name: d.name, link: link)
                }
                // Refreshed on connect, disconnect and default input changes (AppState).
                let defaultName = AudioDevice.resolvedCaptureDevice(selectedUID: nil)?.localizedName
                onMain {
                    self?.microphones = mapped
                    self?.systemDefaultMicrophoneName = defaultName
                }
            },
            appState.$selectedMicrophoneID.sink { [weak self] id in
                let value: String? = (id.isEmpty || id == "default") ? nil : id
                onMain { self?.storedMicrophoneID = value }
            },
            appState.$dictationStyles.sink { [weak self] styles in onMain { self?.storedStyles = styles } },
            appState.$alertSoundsEnabled.sink { [weak self] on in onMain { self?.storedSounds = on } },
            appState.$launchAtLogin.sink { [weak self] on in onMain { self?.storedOpenAtLogin = on } },
            appState.$historyRetention.sink { [weak self] retention in
                let keep = JotRetentionMapping.keep(from: retention)
                onMain { self?.storedRetention = keep }
            },
            // The pill writes this when it is dragged to a new spot.
            defaults.publisher(for: \.pill_position).sink { [weak self] value in
                let position = JotPillPosition(storageValue: value)
                onMain { self?.storedPillPosition = position }
            },
        ]
    }

    func setShortcut(_ new: DictationShortcut) -> String? {
        let appState = appState
        let result = JotShortcutConversion.binding(from: new) { character in
            appState.keyCodeForCharacter(character).map { UInt16($0) }
        }
        switch result {
        case .failure(let error):
            return error.text
        case .success(let binding):
            if let conflict = JotShortcutConflict.dictationKey(binding, pasteLast: appState.copyAgainShortcut) {
                return conflict
            }
            // The app's own validation (conflicts with tap-to-toggle and Paste Again).
            return appState.setShortcut(binding, for: .hold)
        }
    }

    /// The dictation key's checks (`JotShortcutConversion`), then never the
    /// dictation key or the hands-free shortcut, then AppState's own.
    func setPasteLastShortcut(_ new: DictationShortcut) -> String? {
        let appState = appState
        let result = JotShortcutConversion.binding(from: new) { character in
            appState.keyCodeForCharacter(character).map { UInt16($0) }
        }
        switch result {
        case .failure(let error):
            return error.text
        case .success(let binding):
            if let conflict = JotShortcutConflict.pasteLast(
                binding, hold: appState.holdShortcut, toggle: appState.toggleShortcut) {
                return conflict
            }
            return appState.setShortcut(binding, for: .copyAgain)
        }
    }

    func clearPasteLastShortcut() {
        appState.setShortcut(.disabled, for: .copyAgain)
    }

    /// The dictation key's checks, then AppState's own (never the dictation
    /// key or "Paste last").
    func setHandsFreeShortcut(_ new: DictationShortcut) -> String? {
        let appState = appState
        let result = JotShortcutConversion.binding(from: new) { character in
            appState.keyCodeForCharacter(character).map { UInt16($0) }
        }
        switch result {
        case .failure(let error): return error.text
        case .success(let binding): return appState.setShortcut(binding, for: .toggle)
        }
    }

    func clearHandsFreeShortcut() {
        appState.setShortcut(.disabled, for: .toggle)
    }

    /// "Open Jott" (the island): a key with modifiers, never one of the
    /// dictation shortcuts or "Paste last" (AppState checks).
    func setOpenShortcut(_ new: DictationShortcut) -> String? {
        let appState = appState
        guard !new.isHold else { return JotShortcutConflict.openJottNeedsAKey }
        let result = JotShortcutConversion.binding(from: new) { character in
            appState.keyCodeForCharacter(character).map { UInt16($0) }
        }
        switch result {
        case .failure(let error): return error.text
        case .success(let binding): return appState.setShortcut(binding, for: .openIsland)
        }
    }

    /// Saying "press enter" presses Return after the text.
    var pressEnterCommand: Bool {
        get { storedPressEnter }
        set { appState.isPressEnterVoiceCommandEnabled = newValue }
    }

    func addVoiceMacro(command: String, text: String) -> Bool {
        let c = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.isEmpty, !text.isEmpty,
              !appState.voiceMacros.contains(where: { $0.command.caseInsensitiveCompare(c) == .orderedSame }) else { return false }
        appState.voiceMacros.append(VoiceMacro(command: c, payload: text))
        return true
    }

    func removeVoiceMacro(_ id: JotVoiceMacro.ID) { appState.voiceMacros.removeAll { $0.id == id } }

    func beginShortcutCapture() { appState.suspendHotkeyMonitoringForShortcutCapture() }
    func endShortcutCapture() { appState.resumeHotkeyMonitoringAfterShortcutCapture() }

    /// nil is Automatic: the app's stored "default" follows the system input.
    var selectedMicrophoneID: String? {
        get { storedMicrophoneID }
        set { appState.selectedMicrophoneID = newValue ?? "default" }
    }

    func style(for kind: AppKind) -> DictationStyle { storedStyles[kind] ?? .formal }

    func setStyle(_ style: DictationStyle, for kind: AppKind) {
        appState.dictationStyles[kind] = style
    }

    var soundsEnabled: Bool {
        get { storedSounds }
        set { appState.alertSoundsEnabled = newValue }
    }

    var openAtLogin: Bool {
        get { storedOpenAtLogin }
        set { appState.launchAtLogin = newValue }
    }

    var usesScreenContext: Bool {
        get { storedScreenContext }
        set {
            storedScreenContext = newValue
            UserDefaults.standard.set(newValue, forKey: ScreenContextPolicy.enabledKey)
        }
    }

    var retention: HistoryKeep {
        get { storedRetention }
        set { appState.historyRetention = JotRetentionMapping.retention(from: newValue) }
    }

    var windowAppearance: JotWindowAppearance {
        get { storedAppearance }
        set {
            storedAppearance = newValue
            UserDefaults.standard.set(newValue.rawValue, forKey: JotLookKeys.windowAppearance)
        }
    }

    var pillPosition: JotPillPosition {
        get { storedPillPosition }
        set {
            storedPillPosition = newValue
            UserDefaults.standard.set(newValue.rawValue, forKey: FlowPillPosition.defaultsKey)
        }
    }

    var accentColor: JotAccentChoice {
        get { JotAccentStore.shared.choice }
        set {
            JotAccentStore.shared.choice = newValue
            UserDefaults.standard.set(newValue.storageValue, forKey: JotLookKeys.accentColor)
        }
    }
}

extension UserDefaults {
    /// Key-value observable `pill_position` (`FlowPillPosition.defaultsKey`;
    /// the property name must match the key). Settings and the island read it.
    @objc dynamic var pill_position: String? { string(forKey: FlowPillPosition.defaultsKey) }
}

/// UserDefaults keys for Settings > Appearance. Persisted: never rename.
enum JotLookKeys {
    /// "system", "light" or "dark" (`JotWindowAppearance`).
    static let windowAppearance = "window_appearance"
    /// A preset name ("lagoon", "blue", ...) or "#RRGGBB" (`JotAccentChoice`).
    static let accentColor = "accent_color"
}

// MARK: - Permissions

@MainActor @Observable
final class JotPermissionsAdapter: PermissionsProviding {
    private(set) var microphone: PermissionState = .notDetermined
    private(set) var accessibility: PermissionState = .notDetermined
    /// Told when either permission changes (the level meter waits for the
    /// microphone; hotkeys need Accessibility).
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private let appState: AppState
    @ObservationIgnored private var activeObserver: NSObjectProtocol?

    init(appState: AppState) {
        self.appState = appState
        refresh()
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            onMain { self?.refresh() }
        }
    }

    func requestMicrophone() {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined else {
            refresh()
            return
        }
        appState.requestMicrophoneAccess { [weak self] _ in
            onMain { self?.refresh() }
        }
    }

    func openMicrophoneSettings() {
        appState.openMicrophoneSettings()
    }

    /// Asks the system to list Jott under Accessibility (once) and opens that pane.
    func openAccessibilitySettings() {
        appState.openAccessibilitySettings()
    }

    /// Two cheap status reads; the setup window calls this every 0.7 s.
    func refresh() {
        let mic: PermissionState
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: mic = .granted
        case .notDetermined: mic = .notDetermined
        default: mic = .denied
        }
        let trusted = AXIsProcessTrusted()
        let ax: PermissionState = trusted ? .granted : .notDetermined
        let changed = mic != microphone || ax != accessibility
        if mic != microphone { microphone = mic }
        if ax != accessibility { accessibility = ax }
        if appState.hasAccessibility != trusted { appState.hasAccessibility = trusted }
        if changed { onChange?() }
    }
}

// MARK: - Dictation activity

@MainActor @Observable
final class JotActivityAdapter: DictationActivityProviding {
    /// The app pastes each result into the focused field.
    let typesResults = true
    private(set) var isShortcutPressed = false
    private(set) var phase: DictationPhase = .idle
    private(set) var lastTranscript: String?
    @ObservationIgnored private var cancellables: [AnyCancellable] = []

    init(appState: AppState) {
        cancellables = [
            appState.$isHoldShortcutPressed.sink { [weak self] pressed in
                onMain { if self?.isShortcutPressed != pressed { self?.isShortcutPressed = pressed } }
            },
            appState.$isRecording.combineLatest(appState.$isTranscribing).sink { [weak self] recording, transcribing in
                let phase: DictationPhase = recording ? .listening : (transcribing ? .processing : .idle)
                onMain { if self?.phase != phase { self?.phase = phase } }
            },
            // Only dictations made after launch (or after `resetLastTranscript`).
            appState.$lastTranscript.dropFirst().sink { [weak self] text in
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                onMain { self?.lastTranscript = text }
            },
        ]
    }

    /// Setup's "Try it" step waits for a dictation made after it opened.
    func resetLastTranscript() {
        lastTranscript = nil
    }
}

// MARK: - Input level

/// The Settings meter and setup's microphone step. Meters the selected input
/// with an AVAudioEngine tap only between `startMonitoring()` and
/// `stopMonitoring()`, only once the microphone is allowed, and never while a
/// dictation is recording: then it shows the recorder's own level instead and
/// leaves the device to the recorder. Levels are never recorded or stored.
///
/// The engine starts and stops on its own queue. Starting it takes 100 to
/// 200 ms (the input unit, then the device), and on the main thread that
/// froze the window each time the Settings page came up.
@MainActor @Observable
final class JotInputLevelAdapter: InputLevelProviding {
    private(set) var level: Double = 0

    @ObservationIgnored private let appState: AppState
    @ObservationIgnored private var users = 0
    @ObservationIgnored private var engine: AVAudioEngine?
    /// A start on its way on `audioQueue`; cancelled when the meter is no
    /// longer wanted before it lands.
    @ObservationIgnored private var pendingStart: MeterStart?
    private nonisolated static let audioQueue = DispatchQueue(label: "\(AppName.bundleIdentifier).level-meter",
                                                              qos: .userInitiated)
    /// The recorder is about to open the microphone, or has only just let go
    /// of it. Until this time passes the meter keeps its hands off the device.
    @ObservationIgnored private var recorderClaimUntil = Date.distantPast
    @ObservationIgnored private var watchdog: Timer?
    @ObservationIgnored private var cancellables: [AnyCancellable] = []

    init(appState: AppState) {
        self.appState = appState
        cancellables = [
            // @Published fires before the property changes, so the new value
            // is passed along and the state is looked at again a turn later.
            appState.$isRecording.sink { [weak self] recording in
                onMain { self?.recordingChanged(recording) }
            },
            appState.audioRecorder.$isRecording.sink { [weak self] _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.reconcile() } }
            },
            appState.audioRecorder.$audioLevel.sink { [weak self] value in
                onMain {
                    guard let self, self.appState.isRecording else { return }
                    self.level = Double(min(max(value, 0), 1))
                }
            },
            appState.$selectedMicrophoneID.dropFirst().sink { [weak self] _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.deviceChanged() } }
            },
            // A device came or went, or the default input changed: the
            // automatic choice may be a different microphone now.
            appState.$availableMicrophones.dropFirst().sink { [weak self] _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.deviceChanged() } }
            },
        ]
    }

    func startMonitoring() {
        users += 1
        reconcile()
    }

    func stopMonitoring() {
        users = max(0, users - 1)
        reconcile()
        if users == 0, !appState.isRecording { level = 0 }
    }

    /// Microphone permission may have just been granted.
    func permissionsChanged() {
        reconcile()
    }

    /// Called right before the recorder opens the microphone. If the recording
    /// never actually starts, the claim simply runs out.
    func recordingWillStart() {
        recorderClaimUntil = Date().addingTimeInterval(1.5)
        stopEngine(releasingDeviceNow: true)
        reconcile()
    }

    private func recordingChanged(_ recording: Bool) {
        if recording {
            stopEngine(releasingDeviceNow: true)
        } else {
            level = 0
            // Give the recorder a moment to release the device.
            recorderClaimUntil = Date().addingTimeInterval(0.4)
        }
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.reconcile() } }
    }

    private func deviceChanged() {
        stopEngine()
        reconcile()
    }

    private var recorderBusy: Bool {
        appState.isRecording || appState.audioRecorder.isRecording || Date() < recorderClaimUntil
    }

    /// Brings the tap in line with what is wanted. Safe to call at any time,
    /// from any event; while the meter is wanted but cannot run yet it keeps
    /// a short timer going and asks again.
    private func reconcile() {
        let wanted = users > 0
        let authorized = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        // A start on its way counts as running: it is not asked for twice.
        let running = engine != nil || pendingStart != nil
        switch JotLevelMeterPlan.action(wanted: wanted, recorderBusy: recorderBusy,
                                        authorized: authorized, running: running) {
        case .start: startEngine()
        case .stop: stopEngine()
        case .none: break
        }
        if JotLevelMeterPlan.shouldKeepChecking(wanted: wanted, running: engine != nil || pendingStart != nil) {
            guard watchdog == nil else { return }
            watchdog = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.reconcile() }
            }
        } else {
            watchdog?.invalidate()
            watchdog = nil
        }
    }

    private func startEngine() {
        let start = MeterStart()
        pendingStart = start
        let selectedUID = appState.selectedMicrophoneID
        let deliver: @Sendable (Double) -> Void = { [weak self] value in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.engine != nil, !self.appState.isRecording else { return }
                    self.level = value
                    #if JOT_ACCEPTANCE
                    self.acceptanceBufferCount += 1
                    #endif
                }
            }
        }
        let tap = Self.tapBlock(deliver)
        Self.audioQueue.async { [weak self] in
            guard !start.isCancelled else { return }
            let result = Self.startedEngine(selectedUID: selectedUID, tap: tap)
            // Stopped while it was starting: let go of the device here, so a
            // caller waiting on this queue knows it is free when it returns.
            if start.isCancelled, case .success(let box) = result {
                Self.stop(box.engine)
                return
            }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.pendingStart === start, !start.isCancelled else {
                        if case .success(let box) = result { Self.audioQueue.async { Self.stop(box.engine) } }
                        return
                    }
                    self.pendingStart = nil
                    switch result {
                    case .success(let box):
                        self.engine = box.engine
                        #if JOT_ACCEPTANCE
                        JotAcceptance.log("meter_started")
                        #endif
                    case .failure(let error):
                        #if JOT_ACCEPTANCE
                        JotAcceptance.log("meter_start_failed", ["error": error.message])
                        #else
                        _ = error
                        #endif
                        // Wanted but not running: the watchdog asks again.
                        self.reconcile()
                    }
                }
            }
        }
    }

    /// `releasingDeviceNow`: the recorder is about to open the microphone, so
    /// wait (briefly) until the meter has let go of it, including a start
    /// that was still on its way.
    private func stopEngine(releasingDeviceNow: Bool = false) {
        pendingStart?.cancel()
        pendingStart = nil
        let running = engine
        engine = nil
        if let running {
            let box = EngineBox(engine: running)
            if releasingDeviceNow {
                Self.audioQueue.sync { Self.stop(box.engine) }
            } else {
                Self.audioQueue.async { Self.stop(box.engine) }
            }
            #if JOT_ACCEPTANCE
            JotAcceptance.log("meter_stopped")
            #endif
        } else if releasingDeviceNow {
            Self.audioQueue.sync {}
        }
    }

    /// Opens the input and starts the engine with the tap; on `audioQueue`.
    private nonisolated static func startedEngine(selectedUID: String,
                                                  tap: @escaping AVAudioNodeTapBlock) -> Result<EngineBox, MeterStartError> {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if let uid = AudioDevice.resolvedCaptureDevice(selectedUID: selectedUID)?.uniqueID,
           let deviceID = audioDeviceID(forUID: uid), let unit = input.audioUnit {
            var device = deviceID
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                 &device, UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            return .failure(MeterStartError(message: "no input format"))
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: tap)
        do {
            engine.prepare()
            try engine.start()
            return .success(EngineBox(engine: engine))
        } catch {
            input.removeTap(onBus: 0)
            return .failure(MeterStartError(message: error.localizedDescription))
        }
    }

    /// On `audioQueue`.
    private nonisolated static func stop(_ engine: AVAudioEngine) {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    #if JOT_ACCEPTANCE
    var acceptanceEngineRunning: Bool { engine != nil }
    /// Level updates delivered from the meter's own tap since launch.
    private(set) var acceptanceBufferCount = 0
    #endif

    /// Built outside the main actor: the block runs on the audio thread.
    private nonisolated static func tapBlock(_ deliver: @escaping @Sendable (Double) -> Void) -> AVAudioNodeTapBlock {
        let meter = LevelMeter()
        return { buffer, _ in
            guard let value = meter.level(for: buffer) else { return }
            deliver(value)
        }
    }

    private nonisolated static func audioDeviceID(forUID uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var cfUID = uid as CFString
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { uidPointer in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(MemoryLayout<CFString>.size), uidPointer, &size, &deviceID)
        }
        return status == noErr && deviceID != kAudioObjectUnknown ? deviceID : nil
    }
}

/// The meter's engine, handed between the main thread and the meter's queue;
/// only ever used on one of them at a time.
private struct EngineBox: @unchecked Sendable {
    let engine: AVAudioEngine
}

private struct MeterStartError: Error {
    let message: String
}

/// One start of the meter's engine, which the main thread can call off.
private final class MeterStart: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

/// RMS of one buffer through the same normalizer the recorder uses, on the
/// audio thread. Holds no samples.
private final class LevelMeter: @unchecked Sendable {
    private var normalizer = LiveAudioLevelNormalizer()
    private let lock = NSLock()

    func level(for buffer: AVAudioPCMBuffer) -> Double? {
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return nil }
        let frames = Int(buffer.frameLength)
        let samples = channels[0]
        var sum: Float = 0
        for i in 0..<frames { sum += samples[i] * samples[i] }
        let rms = (sum / Float(frames)).squareRoot()
        lock.lock(); defer { lock.unlock() }
        return Double(normalizer.normalizedLevel(forRMS: rms))
    }
}

// MARK: - Updates

/// The Updates row in Settings > About, over `UpdateController`. Shows the
/// helper's status; the app itself never uses the network.
@MainActor
@Observable
final class JotUpdatesAdapter: UpdatesProviding {
    let isAvailable: Bool
    private(set) var status: JotUpdateStatus?
    private var storedAutomaticUpdates: Bool
    private(set) var isChecking = false
    @ObservationIgnored private let controller: UpdateController
    @ObservationIgnored private var cancellable: AnyCancellable?
    @ObservationIgnored private var checkingCancellable: AnyCancellable?

    init(controller: UpdateController) {
        self.controller = controller
        isAvailable = controller.isAvailable
        storedAutomaticUpdates = controller.automaticUpdates
        status = controller.status
        cancellable = controller.$status.sink { [weak self] status in
            onMain { if self?.status != status { self?.status = status } }
        }
        checkingCancellable = controller.$isChecking.sink { [weak self] checking in
            onMain { if self?.isChecking != checking { self?.isChecking = checking } }
        }
    }

    var automaticUpdates: Bool {
        get { storedAutomaticUpdates }
        set {
            storedAutomaticUpdates = newValue
            controller.automaticUpdates = newValue
        }
    }

    func restartToUpdate() { controller.restartToUpdate() }
    func openReleasePage() { controller.openReleasePage() }
    func checkNow() { controller.checkNow() }
}

// MARK: - Polish

/// The Polish group in Settings, over `PolishController`. The download is
/// the update helper's; this only starts it, shows its progress and stops it.
@MainActor
@Observable
final class JotPolishAdapter: PolishProviding {
    @ObservationIgnored private let controller: PolishController

    init(controller: PolishController) {
        self.controller = controller
    }

    var mode: JotPolishMode {
        get { JotPolishMapping.mode(controller.mode) }
        set { controller.setMode(JotPolishMapping.mode(newValue)) }
    }

    var isMaxAvailable: Bool { controller.isMaxAvailable }

    var status: JotPolishStatus? {
        guard let model = controller.model else { return nil }
        return JotPolishMapping.status(JotPolishMapping.State(
            mode: controller.mode, isMaxAvailable: controller.isMaxAvailable, totalBytes: model.totalBytes,
            installed: controller.isInstalled(model), downloading: controller.isDownloading,
            download: controller.downloadStatus, spaceNeeded: controller.spaceNeeded,
            engineFailed: controller.engineFailed))
    }

    func download() { controller.download() }
    func cancelDownload() { controller.cancelDownload() }
    func retry() { controller.retry() }

    var isReadyToRead: Bool { controller.mode != .off && PolishEngine.shared.isLoaded }

    func prepareToRead(brief: String) {
        guard controller.mode != .off else { return }
        PolishEngine.shared.prepareAnswers(brief: brief)
    }

    /// The island's typed line, through the model's one other entry point
    /// (`PolishEngine.answer`). Never loads the model for it.
    func readLine(_ line: String, brief: String, started: @escaping @MainActor @Sendable () -> Void) async -> JotLineReading {
        guard controller.mode != .off else { return .polishOff }
        guard let model = controller.model, controller.isInstalled(model) else { return .notDownloaded }
        let onStart: @Sendable () -> Void = { DispatchQueue.main.async { MainActor.assumeIsolated { started() } } }
        switch await PolishEngine.shared.answer(brief: brief, input: line, maxTokens: PolishAnswer.maxTokens,
                                                budget: IslandInstruction.readDeadline, onStart: onStart) {
        case .success(let text): return .reply(text)
        case .failure(.notLoaded): return .notReady
        case .failure(.superseded), .failure(.late), .failure(.failed): return .failed
        }
    }
}
