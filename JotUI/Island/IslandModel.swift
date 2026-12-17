import AppKit
import os
import SwiftUI

/// Stages and timings of the island's reads (never the line or the reply).
private let islandLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "jott", category: "island")

// The island's state: what the closed capsule shows, and when open, the bar,
// the chip panels, typed results, rows opened in place and the toast.
// Written only against JotServices (the protocols), so the preview drives it
// with sample data and the app with the real adapters. The window around it
// lives in Sources/Island (IslandController); nothing here knows AppState.

/// What the closed capsule shows. The app maps its pill state onto this.
enum IslandPillState: Equatable {
    case hidden
    case rest
    /// The speech model is loading (first launch, after wake).
    case warmingUp
    /// The speech model failed to load.
    case unavailable
    case listening(handsFree: Bool, micReady: Bool)
    case processing
    /// Something went wrong just now.
    case error
}

/// The only things that appear by themselves. None shows dictated text.
enum IslandPeek: Equatable {
    /// No text field had the cursor: the words are on the clipboard.
    case copied
    /// A password field had the cursor: nothing typed, the words are copied.
    case secureField
    /// Nothing heard, or the speech engine failed; Retry runs the kept audio.
    case notCaught(retry: Bool)
    /// The microphone went away mid-dictation; what was heard is kept.
    case micLost
    /// The microphone gave only silence for the first seconds.
    case cantHear(mic: String?)
    /// A notice from the app (an error sentence), with an optional action.
    case notice(String, action: String?)
}

/// Why Jott can't work right now (an amber dot or a lock on the capsule).
enum IslandBlocker: Equatable {
    case accessibility
    case microphone
    /// Another app holds secure keyboard entry; Jott can't see fn.
    case secureInput(appName: String?)
}

/// The app that was in front when the island opened, and whether it had a
/// text field with the cursor (then Return pastes there; otherwise it copies).
struct IslandPasteTarget: Equatable {
    var appName: String?
    var bundleID: String?
    var canPaste: Bool
}

/// The panel above the bar: one of the three chips', or ⋯ All settings.
enum IslandView: Equatable {
    case mic, polish, here, all
    var isChip: Bool { self != .all }
    static let chips: [IslandView] = [.mic, .polish, .here]
}

/// Keys the island handles itself, before the field (the panel converts NSEvents).
enum IslandKey: Equatable {
    case escape, up, down, left, right, tab
    case enter(command: Bool)
    case copy, closeWindow, undo
    case deleteRow          // ⌘⌫
    case character(String)  // printable, no command
}

/// "Email set to Formal · Undo" in the bar, for 4 s.
struct IslandToast: Equatable {
    var text: String
    var undo: (() -> Void)?
    var id = UUID()
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

/// Text widths for the shapes that hug a line of text (the shape is sized
/// from the model, never measured from the views per frame).
@MainActor
enum IslandMeasure {
    static func width(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)]).width)
    }
}

/// What the app does for the island. The controller fills these in.
@MainActor
struct IslandActions {
    /// Paste `text` into the app that was in front (fold first).
    var paste: (String) -> Void = { _ in }
    var copy: (String) -> Void = { _ in }
    var close: () -> Void = {}
    var openAccessibilitySettings: () -> Void = {}
    var openMicrophoneSettings: () -> Void = {}
    /// The peek's Retry (runs the kept audio of the newest failed dictation).
    var retryLast: () -> Void = {}
    /// The notice peek's action ("Undo" a cancelled dictation).
    var noticeAction: () -> Void = {}
    /// The hands-free capsule's two buttons.
    var cancelHandsFree: () -> Void = {}
    var stopHandsFree: () -> Void = {}
    /// The island's own shortcut ("⌃⌥J"), for the hint and Shortcut.
    var openShortcutLabel: () -> String = { "⌃⌥J" }
    var openAbout: () -> Void = {}
    var quit: () -> Void = {}
    /// The kind of an app, by bundle identifier (the app's table).
    var kindOf: (String?) -> AppKind = { _ in .other }
}

@MainActor
@Observable
final class IslandModel {
    @ObservationIgnored let services: JotServices
    @ObservationIgnored var actions = IslandActions()

    // MARK: Closed

    var pill: IslandPillState = .rest
    /// Displayed voice level 0...1 while listening (eased by the app).
    var voiceLevel: Double = 0
    var peek: IslandPeek?
    var blocker: IslandBlocker?
    /// The pointer dwelt on the capsule: it lifts.
    var hovering = false
    /// "⌃⌥J" inside the lifted capsule, the first three hovers only.
    var showsHint = false
    var pressed = false

    // MARK: Open

    private(set) var isOpen = false
    private(set) var view: IslandView?
    var query = "" {
        didSet { if query != oldValue { queryChanged() } }
    }
    /// The field has the cursor (for typing; fn always folds the island and
    /// dictates into the app behind it).
    var fieldFocused = false
    /// Rows opened in place, outermost first (one per list).
    private(set) var expanded: [String] = []
    /// The keyboard's (and pointer's) row in the top list.
    var highlight: String?
    private(set) var moreOpen = false
    /// Arrow keys are on the chips (0...2).
    private(set) var chipFocus: Int?
    private(set) var toast: IslandToast?
    /// The row just run: its check shows for 380 ms.
    private(set) var done: String?
    /// The typing paused (470 ms): "Nothing for …" may show.
    private(set) var paused = false
    var pasteTarget: IslandPasteTarget?
    /// The pointer inside the glass, for the rim's light (window coordinates).
    var pointer: CGPoint?
    /// The open panel's content height, as laid out (before the cap).
    var contentHeight: CGFloat = 0
    /// What the model made of the line.
    private(set) var line: IslandLineState = .idle
    /// Return was pressed while the line was being read.
    @ObservationIgnored private var returnPending = false
    /// "Max is ready." after a download.
    var maxReady = false

    var reduceMotionOverride: Bool?
    var reduceTransparencyOverride: Bool?
    /// The tallest the open island may be (the screen's room).
    var maxHeight: CGFloat = IslandMetric.maxHeight
    /// Where the island's centre is, in the window (the controller keeps it
    /// on the same screen pixels as the window grows and shrinks).
    var anchorX: CGFloat = 300
    /// The window the island draws in (the controller sizes it).
    var windowSize = CGSize(width: 600, height: 520)
    /// The island's baseline above the window's bottom edge.
    var bottomPad: CGFloat = 0
    /// The open island's centre relative to the capsule's, so near a screen
    /// edge it slides into the screen while the capsule stays put.
    var offsetX: CGFloat = 0
    /// Capsule at a top spot: the island grows down.
    var growsDown = false
    /// A capture for the preview: freeze clocks at this time.
    @ObservationIgnored var fixedTime: Double?

    /// The open shape held for the 80 ms its content takes to leave.
    private(set) var foldSize: CGSize?
    @ObservationIgnored private var foldTask: Task<Void, Never>?
    @ObservationIgnored private var lineTask: Task<Void, Never>?
    @ObservationIgnored private var deadlineTask: Task<Void, Never>?
    @ObservationIgnored private var pauseTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var doneTask: Task<Void, Never>?
    @ObservationIgnored private var deleteTask: Task<Void, Never>?
    @ObservationIgnored private var pendingDelete: DictationEntry?

    init(services: JotServices) {
        self.services = services
    }

    var reduceMotion: Bool { reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    // MARK: Open and fold

    /// Opens the bar (the field takes the cursor; chips rise).
    func open(_ view: IslandView? = nil) {
        peek = nil
        hovering = false
        showsHint = false
        query = ""
        expanded = []
        moreOpen = false
        chipFocus = nil
        highlight = nil
        fieldFocused = true
        foldTask?.cancel()
        foldSize = nil
        self.view = view
        isOpen = true
        highlight = homeRow
        if view == .mic { services.inputLevel.startMonitoring() }
        // Every read starts with the same task: processed now, while the
        // user looks, a read only adds its line.
        if let p = services.polish, p.mode != .off { p.prepareToRead(brief: IslandInstruction.brief) }
    }

    func close() {
        guard isOpen else { return }
        if view == .mic { services.inputLevel.stopMonitoring() }
        // The content leaves first (80 ms), then the glass folds.
        foldSize = shapeSize
        foldTask?.cancel()
        foldTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            self?.foldSize = nil
        }
        commitPendingDelete()
        isOpen = false
        view = nil
        chipFocus = nil
        expanded = []
        moreOpen = false
        fieldFocused = false
        toast = nil
        pointer = nil
    }

    /// A chip, or ⋯: opens its panel, or closes it when it is the one open.
    func show(_ v: IslandView?) {
        let next = v == view ? nil : v
        if view == .mic, next != .mic { services.inputLevel.stopMonitoring() }
        if next == .mic, view != .mic { services.inputLevel.startMonitoring() }
        if next != nil, !query.isEmpty { query = "" }
        expanded = []
        moreOpen = false
        view = next
        highlight = homeRow
    }

    // MARK: Shape (from the model, never measured per frame)

    /// The glass's size right now.
    var shapeSize: CGSize {
        if let foldSize, !isOpen { return foldSize }
        if isOpen { return CGSize(width: IslandMetric.width, height: openHeight) }
        if let peek { return peekSize(peek) }
        switch pill {
        case .hidden: return IslandMetric.rest
        case .rest, .warmingUp, .unavailable, .error:
            if hovering {
                if blocker != nil { return CGSize(width: blockerWidth, height: 26) }
                return showsHint ? IslandMetric.hoverHint : IslandMetric.hover
            }
            return IslandMetric.rest
        case .listening(let handsFree, _):
            return handsFree ? CGSize(width: IslandMetric.bars.width + 52, height: 26) : IslandMetric.bars
        case .processing:
            return IslandMetric.bars
        }
    }

    /// Bar, chip room and the panel or results (capped; the rest scrolls).
    var openHeight: CGFloat {
        let chipRoom = (view?.isChip ?? false) && !showsResults ? IslandMetric.chipRoom : 0
        guard hasPanel else { return IslandMetric.barHeight }
        return IslandMetric.barHeight + chipRoom + panelHeight
    }

    /// The scroller's height: its content plus 8 pt above and below, capped.
    var panelHeight: CGFloat {
        let chipRoom = (view?.isChip ?? false) && !showsResults ? IslandMetric.chipRoom : 0
        let cap = min(IslandMetric.panelCap, maxHeight - IslandMetric.barHeight) - chipRoom
        return min(contentHeight + 16, max(cap, 60))
    }

    /// Something above the bar (a panel, or results).
    var hasPanel: Bool { showsResults || view != nil }
    var showsResults: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty && !results.isEmpty }
    /// The chips stand above the bar (no text typed, no ⋯ panel).
    var showsChips: Bool { isOpen && query.isEmpty && view != .all }

    // MARK: Peeks and blockers

    var blockerWidth: CGFloat { IslandMeasure.width(blockerText, size: 12, weight: .medium) + 12 + 24 + 4 }

    var blockerText: String {
        switch blocker {
        case .accessibility: return "Jott needs Accessibility \u{00B7} Fix"
        case .microphone: return "Jott needs the microphone \u{00B7} Fix"
        case .secureInput(let app?): return "Keys are locked by \(app)"
        case .secureInput(nil): return "Another app has locked the keys"
        case nil: return ""
        }
    }

    func peekText(_ p: IslandPeek) -> (label: String, action: String?) {
        switch p {
        case .copied: return ("Copied", "\u{2318}V")
        case .secureField: return ("Password field \u{00B7} Copied", "\u{2318}V")
        case .notCaught(let retry): return ("Didn\u{2019}t catch that", retry ? "Retry" : nil)
        case .micLost: return ("Mic disconnected \u{00B7} kept", "Retry")
        case .cantHear(let mic): return (mic.map { "Can\u{2019}t hear \($0)" } ?? "Can\u{2019}t hear you", nil)
        case let .notice(text, action): return (text, action)
        }
    }

    func peekSize(_ p: IslandPeek) -> CGSize {
        let t = peekText(p)
        var w = 14 + 8 + IslandMeasure.width(t.label, size: 12, weight: .medium) + 28
        if let action = t.action {
            w += 8 + IslandMeasure.width(action, size: 12, weight: .semibold) + (action == "\u{2318}V" ? 10 : 0)
        }
        return CGSize(width: min(420, w.rounded(.up) + 2), height: 30)
    }

    // MARK: The app in front

    var appKind: AppKind { actions.kindOf(pasteTarget?.bundleID) }
    var appName: String { pasteTarget?.appName ?? "Other apps" }

    // MARK: Results

    /// Dictations newest first.
    var entries: [DictationEntry] { services.history.entries.filter { $0.id != pendingDelete?.id } }

    /// What the line found, worked out once per query and data (views ask
    /// many times a frame), from an index rebuilt only when history changes.
    var results: IslandResults {
        let entries = entries, words = services.dictionary.words
        let historyKey = HistoryKey(entries)
        if searchIndex?.key != historyKey { searchIndex = (historyKey, IslandSearch.Index(entries)) }
        let key = ResultsKey(query: query, history: historyKey, words: words, line: line, paused: paused,
                             app: pasteTarget?.appName, styles: AppKind.allCases.map { services.settings.style(for: $0) })
        if let cached = searchCache, cached.key == key { return cached.results }
        let app = pasteTarget?.appName.map { (name: $0, kind: appKind) }
        // Whether a lone word reads as a name is asked only once the typing
        // pauses (the system's dictionary costs ~250 ms the first time).
        var r = IslandSearch.results(for: query, index: searchIndex!.index, words: words, app: app,
                                     isKnownWord: paused ? Self.isKnownWord : { _ in true })
        r = IslandSearch.rank(r, line: line, style: { self.services.settings.style(for: $0) }, query: query, paused: paused)
        searchCache = (key, r)
        return r
    }

    /// A word the system's dictionary knows (so it reads as a common word,
    /// not a name).
    static func isKnownWord(_ word: String) -> Bool {
        if let known = knownWords[word.lowercased()] { return known }
        let checker = NSSpellChecker.shared
        let range = checker.checkSpelling(of: word.lowercased(), startingAt: 0, language: "en", wrap: false,
                                          inSpellDocumentWithTag: 0, wordCount: nil)
        knownWords[word.lowercased()] = range.location == NSNotFound
        return range.location == NSNotFound
    }

    private static var knownWords: [String: Bool] = [:]

    private struct HistoryKey: Equatable {
        let count: Int, first: DictationEntry.ID?, last: DictationEntry.ID?, firstText: String?
        init(_ e: [DictationEntry]) { count = e.count; first = e.first?.id; last = e.last?.id; firstText = e.first?.text }
    }

    private struct ResultsKey: Equatable {
        let query: String, history: HistoryKey, words: [String], line: IslandLineState, paused: Bool, app: String?
        let styles: [DictationStyle]
    }

    @ObservationIgnored private var searchIndex: (key: HistoryKey, index: IslandSearch.Index)?
    @ObservationIgnored private var searchCache: (key: ResultsKey, results: IslandResults)?

    var polishOn: Bool { (services.polish?.mode ?? .off) != .off }

    // MARK: Rows

    /// The rows Return and the arrows move through, in the top list.
    var rowKeys: [String] {
        if showsResults {
            let r = results
            var keys: [String] = []
            if r.retry { keys.append("retry") }
            if let hit = r.hit { keys += hitRowKeys(hit) }
            keys += r.inline.map(\.key)
            if !r.more.isEmpty { keys += moreOpen ? r.more.map(\.key) : ["more"] }
            return keys
        }
        switch view {
        case .mic?: return micRowKeys
        case .polish?: return []
        case .here?: return DictationStyle.allCases.map { "style-\($0.rawValue)" } + ["other"]
        case .all?: return ["shortcut", "sounds", "openAtLogin", "pressEnter", "voiceMacros", "handsFree", "pasteLast",
                            "microphone", "polish", "writing", "words", "keepHistory", "screenContext"]
        case nil: return []
        }
    }

    var micRowKeys: [String] { ["mic-auto"] + services.settings.microphones.map { "mic-" + $0.id } }

    /// The rows a hit shows open.
    func hitRowKeys(_ hit: IslandItem) -> [String] {
        switch hit {
        case .setting(.writing):
            return DictationStyle.allCases.map { "style-\($0.rawValue)" }
        case .setting(.microphone): return micRowKeys
        case .setting(let s) where s.isToggle: return [hit.key]
        case .setting(.about): return []
        case .setting: return []
        default: return [hit.key]
        }
    }

    /// Where the highlight rests: the chosen row, or the hit.
    var homeRow: String? {
        if showsResults {
            if results.retry { return "retry" }
            if results.answerFirst { return nil }
            switch results.hit {
            case .setting(.writing(let k))?: return "style-" + services.settings.style(for: k).rawValue
            case .setting(.microphone)?: return "mic-" + (services.settings.selectedMicrophoneID ?? "auto")
            default: return rowKeys.first
            }
        }
        switch view {
        case .mic?: return "mic-" + (services.settings.selectedMicrophoneID ?? "auto")
        case .here?: return "style-" + services.settings.style(for: appKind).rawValue
        default: return nil
        }
    }

    func isExpanded(_ key: String) -> Bool { expanded.contains(key) }

    /// Opens a row in place (closing its siblings at that depth), or closes it.
    func toggleExpanded(_ key: String, depth: Int) {
        if expanded.count > depth, expanded[depth] == key {
            expanded = Array(expanded.prefix(depth))
        } else {
            expanded = Array(expanded.prefix(depth)) + [key]
        }
    }

    func openMore() { moreOpen = true; highlight = results.more.first?.key }

    // MARK: Running rows

    /// Return or a click on a result's row.
    func run(_ item: IslandItem) {
        switch item {
        case .change(let c):
            let undo = apply(c)
            finish(item.key, toast: Self.toastText(c), undo: undo)
        case .addWord(let w):
            let d = services.dictionary
            guard case .added(let added) = d.add(w) else { return }
            finish(item.key, toast: "\(added) added to your words", undo: { d.remove(added) })
        case .said(let e):
            paste(e)
        case .setting(let s):
            if s.isToggle { toggle(s) } else { toggleExpanded(item.key, depth: 0) }
        }
    }

    /// Return on a "You said" row: back into the app, or copied.
    func paste(_ e: DictationEntry) {
        guard e.status == .normal else { return }
        if pasteTarget?.canPaste ?? false {
            actions.paste(e.text)
        } else {
            actions.copy(e.text)
            showToast("Copied", undo: nil, seconds: 1.4)
        }
    }

    func copy(_ e: DictationEntry) {
        guard e.status == .normal else { return }
        actions.copy(e.text)
        showToast("Copied", undo: nil, seconds: 1.4)
    }

    /// The check shows, then the field clears and the toast names the change.
    private func finish(_ key: String, toast text: String, undo: @escaping () -> Void) {
        done = key
        doneTask?.cancel()
        doneTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(380))
            guard !Task.isCancelled, let self else { return }
            self.done = nil
            self.query = ""
            self.showToast(text, undo: undo)
        }
    }

    func showToast(_ text: String, undo: (() -> Void)?, seconds: Double = 4) {
        toastTask?.cancel()
        toast = IslandToast(text: text, undo: undo)
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    func undoToast() {
        guard let undo = toast?.undo else { return }
        undo()
        showToast("Undone", undo: nil, seconds: 1.4)
    }

    static func toastText(_ c: IslandChange) -> String {
        switch c {
        case let .spell(word, _): return "\(word) added to your words"
        case let .replace(say, _): return "\u{201C}\(say)\u{201D} added to your words"
        case let .style(kind?, style): return "\(kind.islandTitle) set to \(style.islandTitle)"
        case let .style(nil, style): return "Everything set to \(style.islandTitle)"
        case let .toggle(t, on): return "\(t.title) \(on ? "on" : "off")"
        case .polish(let m): return "Polish set to \(m.title)"
        case .keepHistory(let k): return "History kept for \(k.title.lowercased())"
        }
    }

    /// The hit row's words for a change, with the part to set in bold.
    func changeRow(_ c: IslandChange) -> (text: String, bold: String?, verb: String) {
        switch c {
        case let .spell(word, misheard?): return ("Spell it \(word), not \(misheard)", word, "Add")
        case let .spell(word, nil): return ("Add \u{201C}\(word)\u{201D} to your words", word, "Add")
        case .replace: return (IslandInstruction.sentence(c), nil, "Add")
        case let .style(kind?, style):
            return ("\(kind.islandTitle): \(services.settings.style(for: kind).islandTitle) \u{2192} \(style.islandTitle)", nil, "Change")
        case let .style(nil, style): return ("Everywhere: \(style.islandTitle)", nil, "Change")
        case let .toggle(t, on): return ("\(t.title): \(on ? "Off \u{2192} On" : "On \u{2192} Off")", nil, "Change")
        case .polish(let m): return ("Polish: \((services.polish?.mode ?? .off).title) \u{2192} \(m.title)", nil, "Change")
        case .keepHistory(let k): return ("Keep history: \(services.settings.retention.title) \u{2192} \(k.title)", nil, "Change")
        }
    }

    // MARK: Settings the rows set

    func setStyle(_ style: DictationStyle, for kind: AppKind) { services.settings.setStyle(style, for: kind) }

    func setMicrophone(_ id: String?) { services.settings.selectedMicrophoneID = id }

    func setPolish(_ mode: JotPolishMode) {
        guard let p = services.polish, p.mode != mode else { return }
        if case .downloading = p.status, mode != .max { p.cancelDownload() }
        p.mode = mode
        if mode != .off, case .needsDownload = p.status { p.download() }
    }

    func isOn(_ s: IslandSetting) -> Bool {
        let st = services.settings
        switch s {
        case .sounds: return st.soundsEnabled
        case .openAtLogin: return st.openAtLogin
        case .screenContext: return st.usesScreenContext
        case .pressEnter: return st.pressEnterCommand
        default: return false
        }
    }

    func toggle(_ s: IslandSetting) {
        let st = services.settings
        switch s {
        case .sounds: st.soundsEnabled.toggle()
        case .openAtLogin: st.openAtLogin.toggle()
        case .screenContext: st.usesScreenContext.toggle()
        case .pressEnter: st.pressEnterCommand.toggle()
        default: break
        }
    }

    /// A row's value on the right ("MacBook Pro", "On", "7 days").
    func value(_ s: IslandSetting) -> String {
        let st = services.settings
        switch s {
        case .shortcut: return "\(st.shortcut.isHold ? "Hold " : "")\(Self.keys(st.shortcut.keys)) \u{00B7} \(actions.openShortcutLabel())"
        case .microphone: return micShortName
        case .polish: return polishValue
        case .writing(let k): return st.style(for: k).islandTitle
        case .words: return "\(services.dictionary.words.count) words"
        case .keepHistory: return st.retention.title
        case .voiceMacros: return st.voiceMacros.isEmpty ? "None" : "\(st.voiceMacros.count)"
        case .handsFree: return st.handsFreeShortcut.map { Self.keys($0.keys) } ?? "Off"
        case .pasteLast: return st.pasteLastShortcut.map { Self.keys($0.keys) } ?? "Off"
        default: return ""
        }
    }

    /// "⌃⌥J", "fn ⌘": symbols run together, a named key gets a space.
    static func keys(_ k: [String]) -> String { k.joined(separator: k.contains { $0.count > 1 } ? " " : "") }

    var micShortName: String {
        let st = services.settings
        guard let id = st.selectedMicrophoneID, let mic = st.microphones.first(where: { $0.id == id }) else { return "Automatic" }
        return Self.shortName(mic.name)
    }

    static func shortName(_ name: String) -> String {
        for suffix in [" Microphone", " Mic"] where name.hasSuffix(suffix) && name.count > suffix.count {
            return String(name.dropLast(suffix.count))
        }
        return name
    }

    var polishValue: String {
        guard let p = services.polish else { return "Off" }
        if case .downloading(let f, _, _) = p.status { return "\(p.mode.title) \(Int((min(max(f, 0), 1) * 100).rounded()))%" }
        return p.mode.title
    }

    // MARK: Keyboard

    /// Handles a key the panel saw first. False lets it reach the field.
    func handle(_ key: IslandKey) -> Bool {
        guard isOpen else { return false }
        switch key {
        case .escape:
            fold()
            return true
        case .closeWindow:
            actions.close()
            return true
        case .up:
            if chipFocus != nil { return true }
            let keys = rowKeys
            let i = highlight.flatMap { keys.firstIndex(of: $0) }
            if query.isEmpty, view?.isChip ?? true, i == nil || i == 0 {
                chipFocus = view.flatMap { IslandView.chips.firstIndex(of: $0) } ?? 0
                return true
            }
            move(-1)
            return true
        case .down:
            if chipFocus != nil { chipFocus = nil; highlight = homeRow ?? rowKeys.first; return true }
            move(1)
            return true
        case .left, .right:
            let step = key == .left ? -1 : 1
            if let c = chipFocus {
                chipFocus = min(max(c + step, 0), 2)
                return true
            }
            guard query.isEmpty else { return false }
            if view == .polish, let p = services.polish {
                let all = JotPolishMode.allCases
                let i = all.firstIndex(of: p.mode) ?? 0
                setPolish(all[min(max(i + step, 0), all.count - 1)])
                return true
            }
            return false
        case .enter:
            if let c = chipFocus {
                chipFocus = nil
                show(IslandView.chips[c])
                return true
            }
            return runHighlighted()
        case .copy:
            guard let key = highlight, let e = entry(forKey: key) else { return false }
            copy(e)
            return true
        case .undo:
            if pendingDelete != nil { undoDelete(); return true }
            if toast?.undo != nil { undoToast(); return true }
            return false
        case .deleteRow:
            guard let key = highlight, let e = entry(forKey: key) else { return false }
            delete(e)
            return true
        case .tab:
            return true
        case .character:
            chipFocus = nil
            fieldFocused = true
            return false
        }
    }

    /// Esc folds one level: chip focus, a row opened in place, the more
    /// rows, the text, the panel, then the island.
    func fold() {
        if chipFocus != nil { chipFocus = nil; return }
        if !expanded.isEmpty { expanded.removeLast(); return }
        if moreOpen { moreOpen = false; highlight = rowKeys.first; return }
        if !query.isEmpty { query = ""; return }
        if view != nil { show(nil); return }
        actions.close()
    }

    private func move(_ step: Int) {
        let keys = rowKeys
        guard !keys.isEmpty else { return }
        let i = highlight.flatMap { keys.firstIndex(of: $0) } ?? (step > 0 ? -1 : keys.count)
        highlight = keys[min(max(i + step, 0), keys.count - 1)]
    }

    private func entry(forKey key: String) -> DictationEntry? {
        guard key.hasPrefix("said-") else { return nil }
        return entries.first { "said-" + $0.id.uuidString == key }
    }

    /// Return: the highlighted row does what a click on it does.
    func runHighlighted() -> Bool {
        // The line is still being read: Return runs whatever the read makes
        // the top hit, the moment it lands.
        if highlight == nil, showsResults, results.pending { returnPending = true; return true }
        guard let key = highlight ?? (results.answerFirst && showsResults ? nil : rowKeys.first) else { return false }
        if key == "more" { openMore(); return true }
        if key == "retry" { retryRead(); return true }
        if key.hasPrefix("style-"), let st = DictationStyle(rawValue: String(key.dropFirst(6))) {
            setStyle(st, for: styleKindInFocus)
            return true
        }
        if key.hasPrefix("mic-") {
            let id = String(key.dropFirst(4))
            setMicrophone(id == "auto" ? nil : id)
            return true
        }
        if view == .all, !showsResults {
            let map: [String: IslandSetting] = ["shortcut": .shortcut, "sounds": .sounds, "openAtLogin": .openAtLogin,
                                                "pressEnter": .pressEnter, "voiceMacros": .voiceMacros,
                                                "handsFree": .handsFree, "pasteLast": .pasteLast,
                                                "microphone": .microphone, "polish": .polish, "words": .words,
                                                "keepHistory": .keepHistory, "screenContext": .screenContext]
            if let s = map[key], s.isToggle { toggle(s); return true }
            toggleExpanded(key, depth: 0)
            return true
        }
        if key == "other" { toggleExpanded("other", depth: 0); return true }
        let r = results
        if let item = (r.items).first(where: { $0.key == key }) { run(item); return true }
        return false
    }

    /// The kind the style rows in front of you set: the hit's, or the app's.
    var styleKindInFocus: AppKind {
        if showsResults, case .setting(.writing(let k))? = results.hit { return k }
        return appKind
    }

    // MARK: Deleting a dictation (⌘⌫ on a "You said" row)

    func delete(_ entry: DictationEntry) {
        commitPendingDelete()
        pendingDelete = entry
        searchCache = nil
        showToast("Deleted", undo: { [weak self] in self?.undoDelete() }, seconds: 5)
        deleteTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.commitPendingDelete()
        }
    }

    func undoDelete() {
        deleteTask?.cancel()
        pendingDelete = nil
        searchCache = nil
    }

    func commitPendingDelete() {
        deleteTask?.cancel()
        guard let e = pendingDelete else { return }
        pendingDelete = nil
        services.history.delete(ids: [e.id])
    }

    // MARK: Typed lines

    /// Every keystroke searches at once. After a 470 ms pause "Nothing for"
    /// may show; a line worth reading goes to the model once (never
    /// blocking the field), and a newer line cancels an older reading.
    private func queryChanged() {
        paused = false
        expanded = []
        moreOpen = false
        chipFocus = nil
        if !query.isEmpty, view != nil {
            if view == .mic { services.inputLevel.stopMonitoring() }
            view = nil
        }
        let text = query
        returnPending = false
        startRead(text)
        highlight = homeRow
        pauseTask?.cancel()
        pauseTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(470))
            guard !Task.isCancelled, let self, self.query == text else { return }
            self.paused = true
            if self.highlight == nil { self.highlight = self.homeRow }
        }
    }

    /// Lines the model will read: two words or more, with Polish on and its
    /// model on this Mac. Others are searches at once.
    private func willRead(_ text: String) -> Bool {
        guard IslandInstruction.isWorthReading(text), let p = services.polish else { return false }
        return p.mode != .off && p.status == nil
    }

    /// "Try again" after a read that ran out of time.
    func retryRead() {
        startRead(query, debounce: false)
    }

    /// A short pause after typing, the model reads the line once (never
    /// blocking the field); a newer line cancels an older reading. If no
    /// answer comes by the deadline the row says so; an answer that comes
    /// later for the same line is still taken.
    private func startRead(_ text: String, debounce: Bool = true) {
        lineTask?.cancel()
        deadlineTask?.cancel()
        guard willRead(text), let polish = services.polish else {
            if line != .idle { line = .idle }
            return
        }
        line = polish.isReadyToRead ? .reading : .gettingReady
        lineTask = Task { [weak self] in
            if debounce { try? await Task.sleep(for: .milliseconds(450)) }
            guard !Task.isCancelled else { return }
            let sent = DispatchTime.now()
            islandLog.info("read: sent (\(text.split(separator: " ").count) words)")
            var unavailable: JotLineReading?
            // Untrusted text: only a change Jott's settings can hold, and that
            // the line itself names, gets through.
            let reading = await IslandInstruction.read(text) { task, input in
                // The deadline starts when the model starts on the line
                // (after any wait for it to load), not when it was asked.
                let answer = await polish.readLine(input, brief: task) { [weak self] in
                    guard let self, self.query == text else { return }
                    if self.line == .gettingReady { self.line = .reading }
                    self.armDeadline(text)
                }
                if case .reply(let raw) = answer { return raw }
                if unavailable == nil { unavailable = answer }
                return nil
            }
            let ms = Double(DispatchTime.now().uptimeNanoseconds - sent.uptimeNanoseconds) / 1_000_000
            let what: String = switch (reading, unavailable) {
            case (.change?, _): "a change"
            case (.unsupported?, _): "can't yet"
            case (.search?, _): "a search"
            case (nil, let why?): "no reply (\(why))"
            case (nil, nil): "refused"
            }
            islandLog.info("read: \(what, privacy: .public) after \(Int(ms)) ms\(Task.isCancelled ? " (stale)" : "", privacy: .public)")
            guard !Task.isCancelled, let self, self.query == text else { return }
            self.deadlineTask?.cancel()
            if let reading {
                self.line = .answered(reading)
            } else {
                self.line = unavailable.map(IslandLineState.unavailable) ?? .answered(.search)
            }
            self.lineSettled()
        }
    }

    private func armDeadline(_ text: String) {
        deadlineTask?.cancel()
        deadlineTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(IslandInstruction.readDeadline))
            guard !Task.isCancelled, let self, self.query == text, self.line == .reading else { return }
            islandLog.info("read: no answer in \(IslandInstruction.readDeadline, privacy: .public) s")
            self.line = .timedOut
            self.lineSettled()
        }
    }

    private func lineSettled() {
        highlight = homeRow
        if returnPending {
            returnPending = false
            if line != .timedOut { _ = runHighlighted() }
        }
    }

    /// Makes one checked change through the services; returns its undo.
    private func apply(_ change: IslandChange) -> () -> Void {
        let s = services.settings, d = services.dictionary
        switch change {
        case let .spell(word, misheard):
            let addedWord: String? = if case .added(let w) = d.add(word) { w } else { nil }
            var addedRule: DictionaryReplacement.ID?
            if let r = IslandInstruction.replacementFor(word: word, misheard: misheard),
               case .added(let rule) = d.addReplacement(heard: r.heard, written: word, matchCase: r.matchCase) {
                addedRule = rule.id
            }
            return {
                if let addedWord { d.remove(addedWord) }
                if let addedRule { d.removeReplacement(addedRule) }
            }
        case let .replace(say, type):
            guard case .added(let rule) = d.addReplacement(heard: say, written: type, matchCase: false) else { return {} }
            return { d.removeReplacement(rule.id) }
        case let .style(kind, style):
            let kinds = kind.map { [$0] } ?? AppKind.allCases
            let before = kinds.map { ($0, s.style(for: $0)) }
            for k in kinds { s.setStyle(style, for: k) }
            return { for (k, st) in before { s.setStyle(st, for: k) } }
        case let .toggle(t, on):
            let before = switchValue(t)
            setSwitch(t, on)
            return { [weak self] in self?.setSwitch(t, before) }
        case .polish(let mode):
            let before = services.polish?.mode
            setPolish(mode)
            return { [weak self] in if let before { self?.setPolish(before) } }
        case .keepHistory(let keep):
            let before = s.retention
            s.retention = keep
            return { s.retention = before }
        }
    }

    private func switchValue(_ t: IslandSwitch) -> Bool {
        let s = services.settings
        switch t {
        case .sounds: return s.soundsEnabled
        case .openAtLogin: return s.openAtLogin
        case .screenContext: return s.usesScreenContext
        case .pressEnter: return s.pressEnterCommand
        }
    }

    private func setSwitch(_ t: IslandSwitch, _ on: Bool) {
        let s = services.settings
        switch t {
        case .sounds: s.soundsEnabled = on
        case .openAtLogin: s.openAtLogin = on
        case .screenContext: s.usesScreenContext = on
        case .pressEnter: s.pressEnterCommand = on
        }
    }
}

extension IslandPillState {
    var isListening: Bool { if case .listening = self { return true } else { return false } }
}
