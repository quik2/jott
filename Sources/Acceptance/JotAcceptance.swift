#if JOT_ACCEPTANCE
import AppKit
import Combine
import Foundation

// The acceptance build only (`make acceptance-app`, compiled with
// `-D JOT_ACCEPTANCE`). A normal build compiles none of this file, and every
// hook that calls into it sits inside `#if JOT_ACCEPTANCE` too.
//
// It gives the runner in Tools/Acceptance three things, all through one
// folder in the user's temporary directory (`$TMPDIR/jot-acceptance`):
//   - events.jsonl: one JSON line per significant event, appended here.
//   - audio.path:   when it names an existing file, each finished recording
//                   is replaced by that file before it is transcribed (the
//                   only way to dictate speech when nobody can speak).
//   - cmd/, resp/:  a command channel: the runner drops cmd/<n>.json, the app
//                   runs it on the main thread with the same calls the window
//                   makes, and answers in resp/<n>.json.
// Most events are observed from published state; the rest come from a few
// hooks in AppState, AudioRecorder, RecordingOverlay and JotInputLevelAdapter.

enum JotAcceptance {
    static let directory: URL = {
        let base = ProcessInfo.processInfo.environment["JOT_ACCEPTANCE_DIR"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("jot-acceptance", isDirectory: true)
        for sub in ["", "cmd", "resp"] {
            try? FileManager.default.createDirectory(
                at: base.appendingPathComponent(sub, isDirectory: true), withIntermediateDirectories: true)
        }
        return base
    }()

    private static let lock = NSLock()

    /// Appends one event. Any thread.
    static func log(_ event: String, _ fields: [String: Any] = [:]) {
        var line = fields
        line["event"] = event
        line["t"] = ProcessInfo.processInfo.systemUptime
        guard JSONSerialization.isValidJSONObject(line),
              var data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else { return }
        data.append(0x0A)
        lock.lock(); defer { lock.unlock() }
        let url = directory.appendingPathComponent("events.jsonl")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    // MARK: Audio substitution

    /// Called with each finished recording (any thread). When `audio.path`
    /// names a file, its bytes replace the recording's, keeping the
    /// recording's own name and place.
    static func substituteRecording(at url: URL) {
        let control = directory.appendingPathComponent("audio.path")
        guard let raw = try? String(contentsOf: control, encoding: .utf8) else { return }
        let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return }
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            try data.write(to: url, options: .atomic)
            log("audio_substituted", ["fixture": path, "file": url.path])
        } catch {
            log("audio_substitution_failed", ["error": error.localizedDescription])
        }
    }

    // MARK: Attaching to the running app

    @MainActor static var probe: JotAcceptanceProbe?

    @MainActor
    static func attach(_ probe: JotAcceptanceProbe) {
        self.probe = probe
        probe.start()
    }
}

/// What the probe needs from the app delegate: the same adapters the window
/// uses, and the window itself.
@MainActor
struct JotAcceptanceHost {
    let appState: AppState
    let history: JotHistoryAdapter
    let dictionary: JotDictionaryAdapter
    let settings: JotSettingsAdapter
    let inputLevel: JotInputLevelAdapter
    let showMainWindow: (JotSection) -> Void
    let closeMainWindow: () -> Void
    let mainWindowVisible: () -> Bool
    let showSettings: (JotSettingsSection?) -> Void
    let closeSettings: () -> Void
}

@MainActor
final class JotAcceptanceProbe {
    private let host: JotAcceptanceHost
    private var cancellables: [AnyCancellable] = []
    private var commandTimer: Timer?
    private var lastPillState = ""
    private var knownHistory: [UUID: String] = [:]

    init(host: JotAcceptanceHost) {
        self.host = host
    }

    func start() {
        let appState = host.appState
        JotAcceptance.log("app_launched", ["pid": Int(ProcessInfo.processInfo.processIdentifier)])
        knownHistory = Dictionary(uniqueKeysWithValues: appState.pipelineHistory.map { ($0.id, Self.signature($0)) })
        cancellables = [
            appState.$isRecording.removeDuplicates().dropFirst().sink { recording in
                JotAcceptance.log(recording ? "recording_on" : "recording_off")
            },
            appState.$isTranscribing.removeDuplicates().dropFirst().sink { transcribing in
                JotAcceptance.log(transcribing ? "transcribing_on" : "transcribing_off")
            },
            appState.$statusText.removeDuplicates().dropFirst().sink { status in
                JotAcceptance.log("status", ["text": status])
            },
            appState.$errorMessage.removeDuplicates().dropFirst().sink { message in
                guard let message else { return }
                JotAcceptance.log("error_shown", ["message": message])
            },
            appState.$speechEngineState.removeDuplicates().sink { state in
                JotAcceptance.log("engine", ["state": "\(state)"])
            },
            appState.$pipelineHistory.dropFirst().sink { [weak self] items in
                self?.historyChanged(items)
            },
        ]
        if let model = appState.overlayManager.acceptancePillModel {
            observePill(model)
        } else {
            // The pill is made on the first call into the overlay manager.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let model = self.host.appState.overlayManager.acceptancePillModel else { return }
                    self.observePill(model)
                }
            }
        }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollCommands() }
        }
        RunLoop.main.add(timer, forMode: .common)
        commandTimer = timer
    }

    // MARK: Observed events

    private func observePill(_ model: FlowPillModel) {
        cancellables.append(model.objectWillChange.sink { [weak self, weak model] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let model else { return }
                    let state = "\(model.pillState)"
                    guard state != self.lastPillState else { return }
                    self.lastPillState = state
                    JotAcceptance.log("pill", ["state": state])
                }
            }
        })
        cancellables.append(model.$notice.removeDuplicates().dropFirst().sink { notice in
            if let notice {
                JotAcceptance.log("notice_shown", ["title": notice.title, "action": notice.action?.title ?? ""])
            } else {
                JotAcceptance.log("notice_gone")
            }
        })
        cancellables.append(model.$hint.removeDuplicates().dropFirst().sink { hint in
            if let hint { JotAcceptance.log("hint_shown", ["text": hint.text, "key": hint.keyLabel ?? ""]) }
            else { JotAcceptance.log("hint_gone") }
        })
        cancellables.append(model.$triggerMode.removeDuplicates().dropFirst().sink { mode in
            JotAcceptance.log("pill_mode", ["mode": mode == .toggle ? "toggle" : "hold"])
        })
    }

    private static func signature(_ item: PipelineHistoryItem) -> String {
        "\(item.status)|\(item.cleanedTranscript)|\(item.timings)"
    }

    /// New and changed rows are always among the newest (history is newest
    /// first), so only the first 60 are compared; removals by id. Keeps the
    /// probe from adding its own cost to the history timing it measures.
    private func historyChanged(_ items: [PipelineHistoryItem]) {
        for item in items.prefix(60) {
            let signature = Self.signature(item)
            let fields: [String: Any] = [
                "id": item.id.uuidString, "status": item.status, "cleaned": item.cleanedTranscript,
                "raw": item.rawTranscript, "timings": item.timings, "audio": item.audioFileName ?? "",
                "app": item.targetApp?.bundleIdentifier ?? "",
            ]
            if let previous = knownHistory[item.id] {
                if previous != signature { JotAcceptance.log("history_updated", fields) }
            } else {
                JotAcceptance.log("history_written", fields)
            }
            knownHistory[item.id] = signature
        }
        if items.count < knownHistory.count || items.count > 60 {
            let ids = Set(items.map(\.id))
            for id in knownHistory.keys where !ids.contains(id) {
                JotAcceptance.log("history_removed", ["id": id.uuidString])
                knownHistory[id] = nil
            }
        }
    }

    // MARK: Command channel

    private var busy: Set<String> = []

    private func pollCommands() {
        let cmdDir = JotAcceptance.directory.appendingPathComponent("cmd", isDirectory: true)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: cmdDir.path) else { return }
        for name in names.sorted() where name.hasSuffix(".json") && !busy.contains(name) {
            let url = cmdDir.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url),
                  let command = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            try? FileManager.default.removeItem(at: url)
            busy.insert(name)
            let id = (name as NSString).deletingPathExtension
            Task { @MainActor in
                let reply = await self.run(command)
                self.respond(id: id, reply)
                self.busy.remove(name)
            }
        }
    }

    private func respond(id: String, _ reply: [String: Any]) {
        let respDir = JotAcceptance.directory.appendingPathComponent("resp", isDirectory: true)
        let object = JSONSerialization.isValidJSONObject(reply) ? reply : ["error": "reply not encodable"]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        let temp = respDir.appendingPathComponent(".\(id).tmp")
        try? data.write(to: temp)
        try? FileManager.default.moveItem(at: temp, to: respDir.appendingPathComponent("\(id).json"))
    }

    private func run(_ command: [String: Any]) async -> [String: Any] {
        let appState = host.appState
        let name = command["name"] as? String ?? ""
        switch name {
        case "ping":
            return ["ok": true, "engine": "\(appState.speechEngineState)",
                    "hotkeys": appState.hotkeyMonitoringErrorMessage == nil,
                    "accessibility": AXIsProcessTrusted()]
        case "state":
            return state()
        case "setStyle":
            guard let kind = AppKind(rawValue: command["kind"] as? String ?? ""),
                  let style = DictationStyle(rawValue: command["style"] as? String ?? "") else {
                return ["error": "bad kind or style"]
            }
            host.settings.setStyle(style, for: kind)
            return ["ok": true]
        case "setPolish":
            // {"mode": "off"|"on"|"max", "models": "<folder>"?, "deadline": seconds?}
            let mode = PolishMode(rawValue: command["mode"] as? String ?? "") ?? .off
            let models = (command["models"] as? String).map { URL(fileURLWithPath: $0, isDirectory: true) }
            let deadline = (command["deadline"] as? NSNumber)?.doubleValue
            PolishController.shared.acceptanceConfigure(mode: mode, modelsDirectory: models, deadline: deadline)
            let request = PolishController.shared.request(glossary: [])
            return ["mode": mode.rawValue, "active": request != nil]
        case "clearReplacements":
            for replacement in host.dictionary.replacements { host.dictionary.removeReplacement(replacement.id) }
            return ["ok": true]
        case "addReplacement":
            let result = host.dictionary.addReplacement(heard: command["heard"] as? String ?? "",
                                                        written: command["written"] as? String ?? "",
                                                        matchCase: command["matchCase"] as? Bool ?? false)
            return ["ok": true, "result": "\(result)"]
        case "setShortcut":
            let keys = command["keys"] as? [String] ?? []
            if let error = host.settings.setShortcut(DictationShortcut(keys: keys, isHold: true)) {
                return ["error": error]
            }
            return ["ok": true, "shortcut": host.settings.shortcut.keys]
        case "setPasteLast":
            let keys = command["keys"] as? [String] ?? []
            if let error = host.settings.setPasteLastShortcut(DictationShortcut(keys: keys, isHold: false)) {
                return ["error": error]
            }
            return ["ok": true, "shortcut": host.settings.pasteLastShortcut?.keys ?? []]
        case "clearPasteLast":
            host.settings.clearPasteLastShortcut()
            return ["ok": true]
        case "history":
            return ["rows": appState.pipelineHistory.map { item -> [String: Any] in
                ["id": item.id.uuidString, "status": item.status, "cleaned": item.cleanedTranscript,
                 "raw": item.rawTranscript, "timings": item.timings, "audio": item.audioFileName ?? "",
                 "app": item.targetApp?.bundleIdentifier ?? ""]
            }]
        case "entries":
            return ["entries": host.history.entries.map { entry -> [String: Any] in
                ["id": entry.id.uuidString, "text": entry.text, "status": "\(entry.status)",
                 "canRetry": entry.canRetry, "audioSeconds": entry.audioSeconds ?? -1, "words": entry.words]
            }]
        case "retry":
            guard let id = UUID(uuidString: command["id"] as? String ?? "") else { return ["error": "bad id"] }
            let result = await host.history.retry(id)
            JotAcceptance.log("retry_done", ["id": id.uuidString, "result": "\(result)"])
            return ["ok": true, "result": "\(result)"]
        case "weekStats":
            // What Home's week card shows: entries with text, in the last seven days by date.
            let counted = host.history.entries.filter { $0.status == .normal }
            let stats = JotInsights.stats(for: JotInsights.entries(counted, in: .week, now: Date()))
            return ["words": stats.words, "wpm": stats.wordsPerMinute ?? -1, "count": stats.count,
                    "rows": appState.pipelineHistory.count]
        case "seedHistory":
            let count = (command["count"] as? NSNumber)?.intValue ?? 0
            appState.acceptanceSeedHistory(count: count)
            return ["ok": true, "rows": appState.pipelineHistory.count]
        case "deleteAllHistory":
            host.history.deleteAll()
            return ["ok": true]
        case "showWindow":
            let section = JotSection(rawValue: command["section"] as? String ?? "") ?? .home
            host.showMainWindow(section)
            return ["ok": true]
        case "closeWindow":
            host.closeMainWindow()
            return ["ok": true]
        case "showSettings":
            host.showSettings(JotSettingsSection(rawValue: command["section"] as? String ?? ""))
            return ["ok": true]
        case "closeSettings":
            host.closeSettings()
            return ["ok": true]
        // Settings > Microphone's Test and Stop call exactly these.
        case "startMeter":
            host.inputLevel.startMonitoring()
            return ["ok": true]
        case "stopMeter":
            host.inputLevel.stopMonitoring()
            return ["ok": true]
        case "resetHint":
            for key in ["hold_hint_last_shown", "hold_hint_shown_day", "hold_hint_shown_on_day", "typed_dictation_count"] {
                UserDefaults.standard.removeObject(forKey: key)
            }
            return ["ok": true]
        case "pillGeometry":
            return appState.overlayManager.acceptanceGeometry()
        default:
            return ["error": "unknown command \(name)"]
        }
    }

    private func state() -> [String: Any] {
        let appState = host.appState
        var reply: [String: Any] = [
            "isRecording": appState.isRecording,
            "isTranscribing": appState.isTranscribing,
            "status": appState.statusText,
            "lastTranscript": appState.lastTranscript,
            "meterRunning": host.inputLevel.acceptanceEngineRunning,
            "meterBuffers": host.inputLevel.acceptanceBufferCount,
            "meterLevel": host.inputLevel.level,
            "windowVisible": host.mainWindowVisible(),
            "frontmost": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "",
        ]
        if let model = appState.overlayManager.acceptancePillModel {
            reply["pill"] = "\(model.pillState)"
            reply["notice"] = model.notice?.title ?? ""
            reply["hint"] = model.hint?.text ?? ""
        }
        return reply
    }
}
#endif
