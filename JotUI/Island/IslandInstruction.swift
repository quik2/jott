import Foundation

// The island's one field understands plain words. A line is either a search
// or something the user is telling Jott ("Minna, not Min", "very casual with
// friends", "turn the sounds off"). The local model reads the line (Polish's
// engine, on this Mac) and answers with one JSON object naming one change;
// this file holds the brief it gets and, above all, the validation: the
// answer is untrusted text, and only a change Jott's settings can actually
// hold gets through. Everything else is refused, never guessed at. Pure, so
// the tests hold it.

/// A change Jott can make, already checked.
enum IslandChange: Equatable {
    /// Spell `word` this way (Words, and so Whisper's hint). With `misheard`,
    /// also replace that misheard form (case-aware when it has a capital).
    case spell(word: String, misheard: String?)
    /// A text shortcut: when you say `say`, Jott types `type`.
    case replace(say: String, type: String)
    /// The style for one kind of app, or for all of them (nil).
    case style(kind: AppKind?, style: DictationStyle)
    case toggle(IslandSwitch, on: Bool)
    case polish(JotPolishMode)
    case keepHistory(HistoryKeep)
}

/// The switches a line may flip.
enum IslandSwitch: String, CaseIterable {
    case sounds, openAtLogin = "open at login", screenContext = "use what's on screen", pressEnter = "press enter"

    /// The words this switch answers to (a line changing it must name it).
    var answersTo: [String] {
        switch self {
        case .sounds: return ["sound", "beep"]
        case .openAtLogin: return ["login", "log in", "startup"]
        case .screenContext: return ["screen"]
        case .pressEnter: return ["enter"]
        }
    }

    var title: String {
        switch self {
        case .sounds: return "Sounds"
        case .openAtLogin: return "Open at login"
        case .screenContext: return "Use what\u{2019}s on screen"
        case .pressEnter: return "Say \u{201C}press enter\u{201D} to send"
        }
    }
}

/// What reading a line came to.
enum IslandReading: Equatable {
    /// A search, or nothing to do: no row.
    case search
    case change(IslandChange)
    /// An instruction no setting can hold ("don't use exclamation marks at
    /// work"); `about` is the model's short name for it, shown plainly.
    case unsupported(about: String?)
}

enum IslandInstruction {
    /// Lines worth giving the model: two words or more (one word is a search
    /// or a word to add), not too long to be an instruction.
    static func isWorthReading(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.split(whereSeparator: \.isWhitespace).count >= 2 && t.count <= 160 && !t.contains(where: \.isNewline)
    }

    /// The task for the model's one turn (after Polish's own instructions,
    /// which stay cached). It names every change Jott can make and nothing else.
    static let brief = """
        This turn is not a transcript: do not rewrite anything. The line below was typed into Jott's search \
        field. Decide whether it is a search (words they want to find in what they dictated, or a setting's \
        name) or an instruction to Jott, and answer with exactly one JSON object and nothing else.

        Jott can only make these changes:
        {"kind":"spell","word":W,"misheard":M} : always spell the name or term W this way; M is how Jott wrote it wrongly, if they said (else null). "Minna, not Min" -> {"kind":"spell","word":"Minna","misheard":"Min"}.
        {"kind":"replace","say":S,"type":T} : a text shortcut, when they say S Jott types T. T is all of the text to type, with its punctuation. "when I say addr type 1 Main St, Springfield" -> {"kind":"replace","say":"addr","type":"1 Main St, Springfield"}.
        {"kind":"style","where":P,"style":Y} : how formal Jott writes in a kind of app. P is one of "friends", "work", "email", "ai", "everywhere". Y is one of "formal", "casual", "very casual". "casual at work" -> {"kind":"style","where":"work","style":"casual"}.
        {"kind":"setting","name":N,"on":B} : N is one of "sounds" (the start and stop sounds), "open at login", "use what's on screen" (reading the screen to spell names), "press enter" (saying "press enter" presses Return); B is true or false. "turn the sounds off" -> {"kind":"setting","name":"sounds","on":false}.
        {"kind":"polish","mode":X} : the AI clean-up; X is one of "off", "on", "best" (the larger model). "use the best model" -> {"kind":"polish","mode":"best"}.
        {"kind":"keep","for":F} : how long history is kept; F is one of "1 day", "7 days", "30 days", "forever". "keep a month of history" -> {"kind":"keep","for":"30 days"}.
        {"kind":"unsupported","about":A} : an instruction none of the above can hold; A names it in three to six plain words.
        {"kind":"search"} : anything else.

        Use the user's exact spelling and capitals for names. Never invent a change they did not ask for.
        """

    /// Reads a line: the model names one change, which is validated against
    /// what the settings can hold and against the line itself. `ask(task,
    /// line)` is the model (the app's `PolishProviding.readLine`, or `make
    /// island-eval`'s engine); nil when it has no answer.
    /// How long a read may take before the row says Jott couldn't read the
    /// line just now. Measured Dec 10 (M2 Max, 41 lines): E4B alone median
    /// 137 ms, max 486; with 12B running in another process at the same time,
    /// E4B median 265, max 894, and 12B max 2,087. Twice the slowest seen,
    /// so ordinary load never trips it.
    static let readDeadline: Double = 4

    static func read(_ line: String, ask: (String, String) async -> String?) async -> IslandReading? {
        guard let raw = await ask(brief, line) else { return nil }
        return validate(raw, line: line)
    }

    /// The answer, validated. Anything malformed, out of range or not one of
    /// the kinds above is refused (`nil`), and the field stays a search.
    /// A change must also come from the line: the names and text it writes
    /// are words the user typed, and the setting it changes is named there in
    /// words that setting answers to (`SettingNames`, `IslandSwitch.answersTo`). A small model maps an ask
    /// no setting can hold onto the nearest one that can ("don't use
    /// exclamation marks at work" -> casual at work); a change the line never
    /// names is refused. A reply that only echoes the line is no answer.
    static func validate(_ reply: String, line: String) -> IslandReading? {
        let typed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard reply.trimmingCharacters(in: .whitespacesAndNewlines) != typed,
              let reading = validate(reply) else { return nil }
        guard case .change(let change) = reading else { return reading }
        return isNamed(change, in: typed) ? reading : .unsupported(about: nil)
    }

    /// Whether the line names this change.
    static func isNamed(_ change: IslandChange, in line: String) -> Bool {
        let text = IslandSearch.fold(line)
        func has(_ s: String) -> Bool { text.contains(IslandSearch.fold(s)) }
        switch change {
        case let .spell(word, misheard):
            return has(word) && (misheard.map(has) ?? true)
        case let .replace(say, type):
            return has(say) && has(type) && SettingNames.shortcut.contains(where: has)
        case .style:
            return SettingNames.style.contains(where: has)
        case .toggle(let t, _):
            return t.answersTo.contains(where: has)
        case .polish:
            return SettingNames.polish.contains(where: has)
        case .keepHistory:
            return SettingNames.history.contains(where: has)
        }
    }

    /// The words each setting answers to: a change to it must name it.
    enum SettingNames {
        static let style = ["formal", "casual", "style", "tone"]
        static let shortcut = ["say", "type", "means", "shortcut", "expand", "replace", "\u{2192}", "->"]
        static let polish = ["polish", "model", "ai"]
        static let history = ["history", "keep"]
    }

    /// The model's answer, checked against what the settings can hold only.
    static func validate(_ reply: String) -> IslandReading? {
        guard let object = firstObject(in: reply) else { return nil }
        guard let kind = (object["kind"] as? String)?.lowercased() else { return nil }
        switch kind {
        case "search":
            return .search
        case "unsupported":
            let about = (object["about"] as? String).map(plainLine).flatMap { $0.isEmpty || $0.count > 60 ? nil : $0 }
            return .unsupported(about: about)
        case "spell":
            guard let word = term(object["word"], maxWords: 4) else { return nil }
            var misheard = term(object["misheard"], maxWords: 4)
            if let m = misheard, IslandSearch.fold(m) == IslandSearch.fold(word) && m == word { misheard = nil }
            return .change(.spell(word: word, misheard: misheard))
        case "replace":
            guard let say = term(object["say"], maxWords: 6, maxLength: ReplacementRules.maxHeardLength),
                  let type = object["type"] as? String else { return nil }
            let written = type.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !written.isEmpty, written.count <= ReplacementRules.maxWrittenLength,
                  IslandSearch.fold(written) != IslandSearch.fold(say) else { return nil }
            return .change(.replace(say: say, type: written))
        case "style":
            guard let place = (object["where"] as? String)?.lowercased(),
                  let style = Self.style(object["style"]) else { return nil }
            if place == "everywhere" || place == "all" { return .change(.style(kind: nil, style: style)) }
            guard let kind = Self.kind(place) else { return nil }
            return .change(.style(kind: kind, style: style))
        case "setting":
            guard let name = (object["name"] as? String)?.lowercased(),
                  let toggle = IslandSwitch.allCases.first(where: { $0.rawValue == name }),
                  let on = object["on"] as? Bool else { return nil }
            return .change(.toggle(toggle, on: on))
        case "polish":
            switch (object["mode"] as? String)?.lowercased() {
            case "off": return .change(.polish(.off))
            case "on": return .change(.polish(.on))
            case "best", "max": return .change(.polish(.max))
            default: return nil
            }
        case "keep":
            let span = (object["for"] as? String)?.lowercased()
            guard let keep = HistoryKeep.allCases.first(where: { $0.title.lowercased() == span }) else { return nil }
            return .change(.keepHistory(keep))
        default:
            return nil
        }
    }

    /// The row's sentence for a change ("Spell it Minna, not Min").
    static func sentence(_ change: IslandChange) -> String {
        switch change {
        case let .spell(word, misheard?): return "Spell it \(word), not \(misheard)"
        case let .spell(word, nil): return "Always spell it \(word)"
        case let .replace(say, type): return "When you say \u{201C}\(say)\u{201D}, type \u{201C}\(oneLine(type))\u{201D}"
        case let .style(kind?, style): return "\(style.islandTitle) \(kind.islandPlace)"
        case let .style(nil, style): return "\(style.islandTitle) everywhere"
        case let .toggle(t, on): return "\(t.title): \(on ? "on" : "off")"
        case .polish(let mode): return "Polish: \(mode == .max ? "Best" : mode.title)"
        case .keepHistory(let keep): return "Keep history for \(keep.title.lowercased())"
        }
    }

    /// A misheard form becomes a replacement only when rewriting it can't
    /// hit an everyday word: it has a capital (then only that exact form is
    /// replaced: "Min" the name, never "min" the minute), several words, or
    /// five letters or more. A short lowercase word stays a spelling hint.
    static func replacementFor(word: String, misheard: String?) -> (heard: String, matchCase: Bool)? {
        guard let m = misheard, IslandSearch.fold(m) != IslandSearch.fold(word) else { return nil }
        let capital = m.contains(where: \.isUppercase)
        guard capital || m.contains(" ") || m.count >= 5 else { return nil }
        return (m, capital)
    }

    // MARK: - Private

    /// The first {...} in the reply (models sometimes wrap it in a fence).
    private static func firstObject(in reply: String) -> [String: Any]? {
        guard let open = reply.firstIndex(of: "{"), let close = reply.lastIndex(of: "}"), open < close,
              let data = String(reply[open...close]).data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object
    }

    /// A name or term: one line, a few words, no markup.
    private static func term(_ value: Any?, maxWords: Int, maxLength: Int = 40) -> String? {
        guard let raw = value as? String else { return nil }
        let t = plainLine(raw)
        guard !t.isEmpty, t.count <= maxLength,
              t.split(separator: " ").count <= maxWords,
              t.contains(where: { $0.isLetter || $0.isNumber }),
              !t.contains(where: { "<>{}[]\"".contains($0) }) else { return nil }
        return t
    }

    private static func plainLine(_ s: String) -> String {
        s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func oneLine(_ s: String) -> String {
        let line = s.replacingOccurrences(of: "\n", with: " ")
        return line.count > 40 ? String(line.prefix(39)) + "\u{2026}" : line
    }

    private static func style(_ value: Any?) -> DictationStyle? {
        switch (value as? String)?.lowercased() {
        case "formal": return .formal
        case "casual": return .casual
        case "very casual", "verycasual", "very_casual": return .veryCasual
        default: return nil
        }
    }

    private static func kind(_ place: String) -> AppKind? {
        switch place {
        case "friends", "personal", "messages": return .personal
        case "work": return .work
        case "email", "mail": return .email
        case "ai", "ai and code", "code": return .aiAndCode
        case "other", "everything else": return .other
        default: return nil
        }
    }
}

// MARK: - Names the island uses

extension DictationStyle {
    var islandTitle: String {
        switch self {
        case .formal: return "Formal"
        case .casual: return "Casual"
        case .veryCasual: return "Very casual"
        }
    }
}

extension AppKind {
    /// "with friends", "at work", "in email", "with AI and code".
    var islandPlace: String {
        switch self {
        case .personal: return "with friends"
        case .work: return "at work"
        case .email: return "in email"
        case .aiAndCode: return "with AI and code"
        case .other: return "everywhere else"
        }
    }

    var islandTitle: String {
        switch self {
        case .personal: return "Friends"
        case .work: return "Work"
        case .email: return "Email"
        case .aiAndCode: return "AI & code"
        case .other: return "Everything else"
        }
    }

    var islandApps: String {
        switch self {
        case .personal: return "Messages, WhatsApp"
        case .work: return "Slack, Teams"
        case .email: return "Mail, Gmail"
        case .aiAndCode: return "Claude, Cursor"
        case .other: return ""
        }
    }
}
