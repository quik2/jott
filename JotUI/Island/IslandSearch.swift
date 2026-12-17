import Foundation

// What a typed line finds, as one ranked list: the top hit (shown already
// open), then extras. Settings match by name, what you said by every word,
// and a single name-like word Jott doesn't know is offered to Your words.
// Lines to tell Jott something are the model's to read (IslandInstruction),
// never parsed here. Pure, so the tests run it.

/// A setting the island can show (as its live control).
enum IslandSetting: Hashable, Sendable {
    case shortcut, sounds, openAtLogin, microphone, polish, words, keepHistory, screenContext
    case pressEnter, voiceMacros, handsFree, pasteLast
    /// The version line with About and Quit.
    case about
    case writing(AppKind)

    static let all: [IslandSetting] = [
        .writing(.aiAndCode), .writing(.work), .writing(.email), .writing(.personal), .writing(.other),
        .microphone, .polish, .sounds, .openAtLogin, .screenContext, .shortcut, .keepHistory, .words,
        .pressEnter, .voiceMacros, .handsFree, .pasteLast, .about,
    ]

    var key: String {
        switch self {
        case .writing(let k): return "writing-\(k.rawValue)"
        default: return "\(self)"
        }
    }

    var title: String {
        switch self {
        case .shortcut: return "Shortcut"
        case .sounds: return "Sounds"
        case .openAtLogin: return "Open at login"
        case .microphone: return "Microphone"
        case .polish: return "Polish"
        case .words: return "Your words"
        case .keepHistory: return "Keep history"
        case .screenContext: return "Spell names from what\u{2019}s on screen"
        case .pressEnter: return "Say \u{201C}press enter\u{201D} to send"
        case .voiceMacros: return "Voice macros"
        case .handsFree: return "Hands-free"
        case .pasteLast: return "Paste last dictation"
        case .about: return "Jott"
        case .writing(let k):
            switch k {
            case .personal: return "Writing to friends"
            case .work: return "Writing at work"
            case .email: return "Writing in email"
            case .aiAndCode: return "Writing in AI & code apps"
            case .other: return "Writing everywhere else"
            }
        }
    }

    var isToggle: Bool { self == .sounds || self == .openAtLogin || self == .screenContext || self == .pressEnter }

    /// The words that find it (whole words; three letters start one).
    var keywords: [String] {
        switch self {
        case .shortcut: return ["shortcut", "hotkey", "keyboard", "fn", "keys", "key"]
        case .sounds: return ["sound", "sounds", "chime", "beep", "audio"]
        case .openAtLogin: return ["login", "startup", "launch", "boot"]
        case .microphone: return ["mic", "microphone", "input", "airpods", "headset", "headphones"]
        case .polish: return ["polish", "filler", "punctuation", "cleanup", "model"]
        case .words: return ["words", "dictionary", "vocabulary", "spelling"]
        case .keepHistory: return ["history", "privacy", "retention"]
        case .screenContext: return ["screen", "names", "spell"]
        case .pressEnter: return ["enter"]
        case .voiceMacros: return ["macro", "macros"]
        case .handsFree: return ["hands", "handsfree", "hands-free"]
        case .pasteLast: return ["paste"]
        case .about: return ["quit", "about", "exit"]
        case .writing(let k):
            switch k {
            case .personal: return ["messages", "texts", "imessage", "whatsapp", "friends", "texting"]
            case .work: return ["slack", "teams", "work"]
            case .email: return ["email", "mail", "gmail", "emails"]
            case .aiAndCode: return ["claude", "cursor", "code", "coding", "chatgpt"]
            case .other: return ["notes", "everything", "else"]
            }
        }
    }
}

/// One thing a line found.
enum IslandItem: Equatable {
    case setting(IslandSetting)
    case said(DictationEntry)
    /// "Add “Name” to your words".
    case addWord(String)
    /// A change the model read from the line (and the line names).
    case change(IslandChange)

    var key: String {
        switch self {
        case .setting(let s): return "set-" + s.key
        case .said(let e): return "said-" + e.id.uuidString
        case .addWord(let w): return "add-" + w
        case .change(let c): return "change-" + IslandInstruction.sentence(c)
        }
    }

    /// The kind's name, for the sub-section headers.
    var group: String {
        switch self {
        case .setting: return "Setting"
        case .said: return "You said"
        case .addWord, .change: return "Teach"
        }
    }
}

/// A quiet line above the results (never selectable).
enum IslandNote: Equatable {
    case cantYet(String?)
    case already(String)
    case nothing(String)
    case unavailable(JotLineReading)

    var text: String {
        switch self {
        case .cantYet(let about?): return "Jott can\u{2019}t change \(about) yet."
        case .cantYet(nil): return "Jott can\u{2019}t change that yet."
        case .already(let s): return s
        case .nothing(let q): return "Nothing for \u{201C}\(q)\u{201D}"
        case .unavailable(.polishOff): return "Turn on Polish and Jott can read lines like this."
        case .unavailable(.notDownloaded): return "Download Polish and Jott can read lines like this."
        case .unavailable(.notReady): return "Polish is still loading. Try again in a moment."
        case .unavailable: return "Jott couldn\u{2019}t read that line."
        }
    }
}

/// What the model made of the line in the field.
enum IslandLineState: Equatable {
    case idle
    /// The model will read it, or is reading it.
    case reading
    /// The model is still loading (just after launch): the read runs the
    /// moment it is ready.
    case gettingReady
    case answered(IslandReading)
    /// The model can't read it right now (Polish off, not downloaded,
    /// still loading, an error).
    case unavailable(JotLineReading)
    /// No answer by the deadline (the GPU was busy, say).
    case timedOut
}

struct IslandResults: Equatable {
    var note: IslandNote?
    var items: [IslandItem] = []
    /// The model is reading the line: "Reading…" holds the answer's place.
    var pending = false
    /// …or is still loading: "Jott is getting ready…".
    var gettingReady = false
    /// The model gave no answer in time: "Jott couldn't read that just now
    /// · Try again" holds it.
    var retry = false

    /// Something other than a result answers the line first (the read, or
    /// what Jott can't do), so no result is the top hit.
    var answerFirst: Bool {
        if pending || retry { return true }
        if case .cantYet? = note { return true }
        return false
    }

    var hit: IslandItem? { answerFirst ? nil : items.first }
    private var rest: [IslandItem] { answerFirst ? items : Array(items.dropFirst()) }
    /// Up to two more inline; the rest behind "Show N more".
    var inline: [IslandItem] { Array(rest.prefix(2)) }
    var more: [IslandItem] { Array(rest.dropFirst(2).prefix(4)) }
    var isEmpty: Bool { note == nil && items.isEmpty && !pending && !retry }
}

enum IslandSearch {
    /// What is searched in each dictation, worked out once per history
    /// (folding every word is most of a search's cost: doing it on every
    /// keystroke took 38 ms a key at 120 dictations and 390 ms at 3,700).
    struct Index {
        struct Item {
            let entry: DictationEntry
            let words: [String]
            /// Sound key -> the lengths of the words that have it.
            let keys: [String: Set<Int>]
        }
        let items: [Item]

        init(_ entries: [DictationEntry]) {
            items = entries.filter { $0.status == .normal }.map { e in
                var keys: [String: Set<Int>] = [:]
                for w in IslandSearch.wordsOf(e.text) where w.count >= 2 {
                    let k = IslandSearch.soundKey(w)
                    if !k.isEmpty { keys[k, default: []].insert(w.count) }
                }
                let words = IslandSearch.wordsOf(IslandSearch.fold(e.text + " " + (e.appName ?? "")))
                return Item(entry: e, words: words, keys: keys)
            }
        }
    }

    /// Words a search for what you said skips.
    static let stopWords: Set<String> = ["not", "the", "and", "settings", "setting", "more", "formal", "casual", "in", "for"]

    /// - Parameters:
    ///   - app: the app in front (its name finds its kind's writing).
    ///   - isKnownWord: a word every dictionary has (never offered to Your words).
    static func results(for rawQuery: String, index: Index, words: [String], app: (name: String, kind: AppKind)? = nil,
                        isKnownWord: (String) -> Bool = { _ in false }) -> IslandResults {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else { return IslandResults() }
        let tokens = fold(query).split(whereSeparator: { $0.isWhitespace || $0 == "," }).map {
            $0.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        }.filter { !$0.isEmpty }
        var scored: [(IslandItem, Int)] = []

        // Settings: a whole word 80, the start of one (three letters) 60.
        let appWord = app.map { fold($0.name) }
        for (order, setting) in IslandSetting.all.enumerated() {
            var keys = setting.keywords
            if let appWord, case .writing(let k) = setting, k == app?.kind { keys.append(appWord) }
            var best = 0
            for t in tokens where t.count >= 2 {
                for k in keys {
                    if k == t { best = max(best, 80) } else if t.count >= 3, !stopWords.contains(t), k.hasPrefix(t) { best = max(best, 60) }
                }
            }
            if setting == .openAtLogin, fold(query).contains("open at login") { best = 85 }
            if best > 0 { scored.append((.setting(setting), best * 100 - order)) }
        }

        // What you said: every word of the line starts a word of it.
        let find = tokens.filter { $0.count >= 3 && !stopWords.contains($0) }
        var said: [DictationEntry] = []
        if !find.isEmpty {
            said = index.items.filter { item in find.allSatisfy { t in item.words.contains { $0.hasPrefix(t) } } }.map(\.entry)
        }
        for (i, e) in said.prefix(20).enumerated() { scored.append((.said(e), (50 - min(i, 49)) * 100)) }

        // One word Jott doesn't know: offer it to Your words when it was
        // misheard (it sounds like something you said) or reads as a name.
        let single = query.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?;:"))
        let isOneWord = single.count >= 3 && single.allSatisfy { $0.isLetter || $0 == "'" || $0 == "\u{2019}" || $0 == "-" }
        if isOneWord, !words.contains(where: { $0.caseInsensitiveCompare(single) == .orderedSame }) {
            let key = soundKey(single)
            let misheard = !key.isEmpty && index.items.contains { item in
                !item.words.contains(fold(single)) && item.keys[key]?.contains(where: { abs($0 - single.count) <= 2 }) == true
            }
            if misheard || (scored.isEmpty && !isKnownWord(single)) {
                let word = single == single.lowercased() ? single.prefix(1).uppercased() + single.dropFirst() : single
                scored.append((.addWord(word), 9_000))
                if misheard {
                    for item in index.items where item.keys[key]?.contains(where: { abs($0 - single.count) <= 2 }) == true
                        && !said.contains(item.entry) {
                        scored.append((.said(item.entry), 3_000))
                    }
                }
            }
        }

        var r = IslandResults()
        r.items = scored.sorted { $0.1 > $1.1 }.map(\.0)
        return r
    }

    /// What the line found, ranked against what the model made of it. A
    /// change the model read (and the line names) is always the top hit; a
    /// read still pending or timed out holds the top place itself, so what
    /// you said is the top hit only when the line is a search or the model
    /// can't read lines at all.
    static func rank(_ found: IslandResults, line: IslandLineState, style: (AppKind) -> DictationStyle,
                     query: String, paused: Bool) -> IslandResults {
        var r = found
        func dropSettings() { r.items.removeAll { if case .setting = $0 { return true } else { return false } } }
        switch line {
        case .reading:
            r.pending = true
        case .gettingReady:
            r.pending = true
            r.gettingReady = true
        case .timedOut, .unavailable(.failed):
            r.retry = true
        case .answered(.change(let c)):
            if case let .style(kind?, s) = c, style(kind) == s {
                r.note = .already("\(kind.islandTitle) is already \(s.islandTitle).")
            } else {
                dropSettings()
                r.items.removeAll { $0 == .change(c) }
                r.items.insert(.change(c), at: 0)
            }
        case .answered(.unsupported(let about)):
            dropSettings()
            r.note = .cantYet(about)
        case .unavailable(let why) where r.items.isEmpty:
            r.note = .unavailable(why)
        default: break
        }
        let typed = query.trimmingCharacters(in: .whitespaces)
        if r.isEmpty, paused, typed.count >= 2 { r.note = .nothing(typed) }
        return r
    }

    /// Lowercased, accents removed ("Anaïs" -> "anais").
    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
    }

    static func wordsOf(_ text: String) -> [String] {
        text.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).map(String.init)
    }

    /// The words of `text` to set in bold for `query`: every word that
    /// starts with one of its words (two letters or more), unless that would
    /// be all of it.
    static func boldRanges(in text: String, for query: String) -> [Range<String.Index>] {
        let tokens = fold(query).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 2 }
        guard !tokens.isEmpty else { return [] }
        var ranges: [Range<String.Index>] = []
        var i = text.startIndex
        while i < text.endIndex {
            guard text[i].isLetter || text[i].isNumber else { i = text.index(after: i); continue }
            var j = i
            while j < text.endIndex, text[j].isLetter || text[j].isNumber || text[j] == "'" || text[j] == "\u{2019}" { j = text.index(after: j) }
            let w = fold(String(text[i..<j]))
            if tokens.contains(where: { w.hasPrefix($0) }) { ranges.append(i..<j) }
            i = j
        }
        let letters = text.filter { $0.isLetter || $0.isNumber }.count
        let bold = ranges.reduce(0) { $0 + text[$1].filter { $0.isLetter || $0.isNumber }.count }
        return bold >= letters ? [] : ranges
    }

    /// A rough sounds-alike key: the first letter, then every consonant
    /// class (Soundex without the length cap) so "anise", "Anaïs" and
    /// "Annice" meet; callers also require similar lengths. Latin letters
    /// only; other scripts get no key and match literally.
    static func soundKey(_ word: String) -> String {
        let letters = fold(word).filter { $0.isLetter }
        guard let first = letters.first, first.isASCII else { return "" }
        func code(_ c: Character) -> Character? {
            switch c {
            case "b", "f", "p", "v": return "1"
            case "c", "g", "j", "k", "q", "s", "x", "z": return "2"
            case "d", "t": return "3"
            case "l": return "4"
            case "m", "n": return "5"
            case "r": return "6"
            default: return nil
            }
        }
        var out = String(first == "k" ? "c" : first)
        var last = code(first)
        for c in letters.dropFirst() {
            let k = code(c)
            if let k, k != last { out.append(k) }
            if c != "h" && c != "w" { last = k }
        }
        return out
    }
}
