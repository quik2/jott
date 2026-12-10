import Foundation

// "Use what's on screen": the text around the cursor in the app the user
// dictates into, read through Accessibility when recording starts
// (`ScreenContextReader`, app only). This file is the pure part, compiled by
// the test runner: what is kept, which apps and fields are never read, the
// bounded walk over an Accessibility tree, the names for Whisper's prompt
// and the block Polish sees. The context lives in memory for one dictation
// and is never written anywhere (docs/DESIGN.md, "What's on screen").

/// What was on screen when one dictation started.
struct ScreenContext: Equatable {
    var appName: String?
    var windowTitle: String?
    /// The focused field's text around the cursor (the draft being edited).
    var draft: String = ""
    var selection: String = ""
    /// Text of the focused window in reading order, bottom-most kept first
    /// when it does not all fit (`ScreenTextWalk`).
    var visibleText: [String] = []

    var isEmpty: Bool {
        (windowTitle ?? "").isEmpty && draft.isEmpty && selection.isEmpty && visibleText.isEmpty
    }

    /// For the log line (sizes only, never text).
    var characterCount: Int {
        (windowTitle?.count ?? 0) + draft.count + selection.count + visibleText.reduce(0) { $0 + $1.count }
    }
}

// MARK: - The setting and the rules about what is never read

enum ScreenContextPolicy {
    /// UserDefaults key of Settings > Privacy > "Use what's on screen".
    /// Missing means on.
    static let enabledKey = "use_screen_context"

    static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: enabledKey) == nil ? true : defaults.bool(forKey: enabledKey)
    }

    /// Password managers and keychains: never read, whatever is focused.
    static let deniedBundleIdentifiers: Set<String> = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.agilebits.onepassword-osx",
        "com.agilebits.onepassword4",
        "com.bitwarden.desktop",
        "com.apple.keychainaccess",
        "com.apple.Passwords",
        "com.lastpass.lastpassmacdesktop",
        "com.dashlane.dashlanephonefinal",
        "com.dashlane.Dashlane",
        "in.sinew.Enpass-Desktop",
        "com.keepassxc.keepassxc",
        "org.keepassxc.keepassxc",
        "com.nordpass.macos.NordPass",
        "com.proton.pass",
    ]

    /// Whether an app may be read at all: never Jott itself, never an app
    /// without a bundle identifier, never a password manager.
    static func allows(bundleIdentifier: String?, ownBundleIdentifier: String?) -> Bool {
        guard let id = bundleIdentifier?.lowercased(), !id.isEmpty else { return false }
        if let own = ownBundleIdentifier?.lowercased(), id == own || id.hasPrefix(own + ".") { return false }
        return !deniedBundleIdentifiers.contains { $0.lowercased() == id }
    }

    /// A password field, by role or subrole. Never read, nor anything inside it.
    static func isSecure(role: String?, subrole: String?) -> Bool {
        role == "AXSecureTextField" || subrole == "AXSecureTextField"
    }

    /// Roles whose own value is text worth keeping. Their children repeat
    /// that text, so the walk does not go into them.
    static let textRoles: Set<String> = ["AXStaticText", "AXTextArea", "AXTextField", "AXComboBox"]

    /// Controls and chrome: nothing in them is part of the conversation.
    static let skippedRoles: Set<String> = [
        "AXButton", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXSlider",
        "AXScrollBar", "AXImage", "AXMenuBar", "AXMenu", "AXMenuItem", "AXIncrementor",
        "AXDisclosureTriangle", "AXValueIndicator", "AXSplitter", "AXGrowArea", "AXProgressIndicator",
        "AXBusyIndicator", "AXColorWell", "AXRuler", "AXHandle",
    ]
}

// MARK: - The bounded walk

/// One element of an Accessibility tree as the walk sees it. The app reads
/// real elements (`ScreenContextReader`); the tests build a fake tree.
protocol ScreenTreeNode {
    var role: String? { get }
    var subrole: String? { get }
    /// The element's own text, asked for only for `textRoles` (so a secure
    /// field's value is never even requested).
    func text() -> String?
    func children() -> [Self]
}

enum ScreenTextWalk {
    struct Limits: Equatable {
        /// Elements visited at most.
        var maxNodes = 2_500
        var maxDepth = 64
        /// Text kept in all.
        var maxCharacters = 4_000
        /// One element's text at most (its end is kept).
        var maxPieceCharacters = 1_000
    }

    /// The window's text in reading order. The walk visits the last child
    /// first, so what is lowest in the window (the newest messages in a chat,
    /// next to its compose field) is read before sidebars and headers, and is
    /// what is kept when the limits or `pastDeadline` cut the walk short.
    /// Secure fields and controls are skipped with everything inside them;
    /// `draft` (the focused field's text, kept on its own) is not repeated.
    static func visibleText<Node: ScreenTreeNode>(
        root: Node,
        draft: String = "",
        limits: Limits = Limits(),
        pastDeadline: () -> Bool = { false }
    ) -> [String] {
        var stack: [(node: Node, depth: Int)] = [(root, 0)]
        var collected: [String] = []  // bottom-most first
        var characters = 0
        var visited = 0
        let draftKey = normalized(draft)
        while let (node, depth) = stack.popLast() {
            if visited >= limits.maxNodes || characters >= limits.maxCharacters || pastDeadline() { break }
            visited += 1
            let role = node.role
            if ScreenContextPolicy.isSecure(role: role, subrole: node.subrole) { continue }
            if let role, ScreenContextPolicy.skippedRoles.contains(role) { continue }
            if let role, ScreenContextPolicy.textRoles.contains(role) {
                guard let raw = node.text() else { continue }
                var piece = normalized(raw)
                if piece.count > limits.maxPieceCharacters { piece = String(piece.suffix(limits.maxPieceCharacters)) }
                guard !piece.isEmpty, piece != draftKey, piece != collected.last else { continue }
                collected.append(piece)
                characters += piece.count
                continue
            }
            guard depth < limits.maxDepth else { continue }
            // Pushed in order, so the last child is popped (visited) first.
            for child in node.children() { stack.append((child, depth + 1)) }
        }
        // Over the limit by the last piece: drop from the top of the window.
        while characters > limits.maxCharacters, collected.count > 1 {
            characters -= collected.removeLast().count
        }
        return collected.reversed()
    }

    /// Whitespace runs collapsed, line breaks kept as single breaks.
    static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

// MARK: - Names for Whisper and Polish

/// The unusual words on screen: names, product terms, @handles, words with
/// capitals inside or digits. Ordinary words, and capitalised words that only
/// start sentences, are left out, because a term in Whisper's prompt is
/// written as given and a term in Polish's glossary is protected.
enum ScreenContextTerms {
    /// Terms added to Whisper's prompt after the Dictionary's.
    static let maxWhisperTerms = 10
    /// Terms Polish may correct toward, after the Dictionary's.
    static let maxGlossaryTerms = 30

    /// Ranked: seen most often first, then seen latest (lowest on screen).
    /// The window title, the draft and the selection count double. Terms the
    /// Dictionary already has (case-insensitively) are left out.
    static func terms(in context: ScreenContext, excluding dictionary: [String] = [], limit: Int = maxGlossaryTerms) -> [String] {
        var pieces: [(text: String, weight: Int, isTitle: Bool)] = []
        if let title = context.windowTitle { pieces.append((title, 2, true)) }
        pieces += context.visibleText.map { ($0, 1, false) }
        if !context.selection.isEmpty { pieces.append((context.selection, 2, false)) }
        if !context.draft.isEmpty { pieces.append((context.draft, 2, false)) }

        let allText = pieces.map(\.text).joined(separator: "\n")
        let lowercaseWords = Set(words(in: allText).map(\.word).filter { $0.first?.isLowercase == true })
        let excluded = Set(dictionary.map { $0.lowercased() })

        var score: [String: (count: Int, last: Int, spelling: String)] = [:]
        var position = 0
        for piece in pieces {
            for term in candidates(in: piece.text, isTitle: piece.isTitle, lowercaseWords: lowercaseWords) {
                position += 1
                let key = term.lowercased()
                guard !excluded.contains(key) else { continue }
                let previous = score[key]
                score[key] = ((previous?.count ?? 0) + piece.weight, position, previous?.spelling ?? term)
            }
        }
        let ranked = score.values
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.last > $1.last }
            .map(\.spelling)
        // "Maya" says nothing "Maya Chen" does not.
        let names = ranked.filter { $0.contains(" ") }.map { Set($0.lowercased().split(separator: " ")) }
        return ranked
            .filter { term in term.contains(" ") || !names.contains { $0.contains(Substring(term.lowercased())) } }
            .prefix(max(0, limit))
            .map { $0 }
    }

    /// Whisper's vocabulary for one dictation: the Dictionary's terms first
    /// (`WhisperSettings.vocabularyTerms` keeps the first ones when the
    /// prompt is full), then up to `maxWhisperTerms` from the screen.
    static func whisperVocabulary(dictionary: String, screenTerms: [String]) -> String {
        let extra = screenTerms.prefix(maxWhisperTerms)
        guard !extra.isEmpty else { return dictionary }
        let lead = dictionary.trimmingCharacters(in: .whitespacesAndNewlines)
        return ([lead].filter { !$0.isEmpty } + Array(extra)).joined(separator: "\n")
    }

    /// The screen's terms that actually reached Whisper's prompt (after the
    /// Dictionary's, within the prompt's limits), as History shows them under
    /// "From screen" for this session. Only words, never the screen's text.
    static func promptedScreenTerms(dictionary: String, screenTerms: [String]) -> [String] {
        let prompted = Set(WhisperSettings.vocabularyTerms(
            fromVocabulary: whisperVocabulary(dictionary: dictionary, screenTerms: screenTerms)).map { $0.lowercased() })
        let dictionaryTerms = Set(WhisperSettings.vocabularyTerms(fromVocabulary: dictionary).map { $0.lowercased() })
        var seen = Set<String>()
        return screenTerms.prefix(maxWhisperTerms).filter {
            let key = $0.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
            return prompted.contains(key) && !dictionaryTerms.contains(key) && seen.insert(key).inserted
        }
    }

    // MARK: Candidates

    /// Words not worth a slot: pronouns, greetings, days and the labels
    /// that apps put next to messages.
    static let stopWords: Set<String> = [
        "i", "i'm", "i'll", "i've", "i'd", "ok", "okay", "yes", "no", "hi", "hey", "hello", "thanks", "thank",
        "sure", "mr", "mrs", "ms", "dr", "am", "pm", "the", "a", "an", "and", "or", "but", "so",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "today", "yesterday",
        "tomorrow", "january", "february", "march", "april", "may", "june", "july", "august", "september",
        "october", "november", "december", "reply", "replies", "thread", "threads", "edited", "new", "send",
        "message", "messages", "search", "home", "edit", "delete", "more", "share", "save", "cancel", "done",
        "close", "open", "settings", "help", "file", "files", "view", "window", "copy", "paste", "undo",
        "redo", "add", "remove", "back", "next", "show", "hide", "mentions", "activity", "later", "channels",
        "channel", "direct", "unread", "draft", "drafts", "sent", "inbox", "archive", "trash", "starred",
        "pinned", "bookmarks", "apps", "huddle", "canvas", "members", "details", "profile", "status", "online",
        "away", "active", "notifications", "preferences", "untitled", "loading", "read", "delivered", "seen",
        "you", "me", "we", "they", "he", "she", "it", "this", "that", "dms", "dm", "faq", "url", "pdf",
    ]

    private struct Word {
        let word: String
        let endsSentence: Bool
        let endsPhrase: Bool
        var isHandle = false
    }

    /// The terms in one piece of text, in order, multi-word names joined
    /// ("Maya Chen"). `lowercaseWords`: words seen in lower case anywhere on
    /// screen, which are ordinary words even when capitalised. A window
    /// title is a name or heading, so its first word is no sentence start.
    static func candidates(in text: String, isTitle: Bool = false, lowercaseWords: Set<String> = []) -> [String] {
        var result: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let tokens = words(in: String(line))
            // Shouting ("THIS IS SO IMPORTANT") is not a row of acronyms.
            let lettered = tokens.filter { $0.word.contains(where: \.isLetter) }
            let shouting = lettered.count >= 2
                && lettered.filter { $0.word.filter(\.isLetter).allSatisfy(\.isUppercase) }.count * 2 > lettered.count
            // A short line of capitalised words is a label (an author, a
            // channel, a heading), so its first word is not a sentence start.
            let isLabel = (1...3).contains(tokens.count)
                && tokens.allSatisfy { $0.word.first?.isUppercase == true || $0.word.first?.isNumber == true }
                && !(tokens.last?.endsSentence ?? false)
            var name: [String] = []
            func flush() {
                if !name.isEmpty { result.append(name.joined(separator: " ")); name = [] }
            }
            for (index, token) in tokens.enumerated() {
                let sentenceStart = index == 0 ? !(isLabel || isTitle) : tokens[index - 1].endsSentence
                let found: Kind? = token.isHandle && token.word.filter(\.isLetter).count >= 2 && token.word.count <= 32
                    ? .other : kind(of: token.word, sentenceStart: sentenceStart, shouting: shouting,
                                    lowercaseWords: lowercaseWords)
                switch found {
                case .capitalised:
                    name.append(token.word)
                    if name.count == 3 || token.endsPhrase { flush() }
                case .other:
                    flush()
                    result.append(token.word)
                case nil:
                    flush()
                }
            }
            flush()
        }
        return result
    }

    private enum Kind { case capitalised, other }

    private static func kind(of word: String, sentenceStart: Bool, shouting: Bool, lowercaseWords: Set<String>) -> Kind? {
        let letters = word.filter(\.isLetter)
        guard (2...32).contains(word.count), !letters.isEmpty,
              !stopWords.contains(word.lowercased()) else { return nil }
        let uppercase = letters.filter(\.isUppercase).count
        let hasDigit = word.contains(where: \.isNumber)
        // A word with letters and digits: "M4", "GPT-5" (not "3pm" or "2nd").
        if hasDigit { return uppercase > 0 ? .other : nil }
        // Capitals inside: "GitHub", "iPhone", "macOS"; an acronym: "QA", "NASA".
        if uppercase == letters.count { return letters.count <= 6 && !shouting ? .other : nil }
        if word.dropFirst().contains(where: \.isUppercase) { return .other }
        // "Maya", "Figma": capitalised, not at a sentence start, never
        // written in lower case on screen.
        guard word.first?.isUppercase == true, !sentenceStart,
              !lowercaseWords.contains(word.lowercased()) else { return nil }
        return .capitalised
    }

    /// Words with their surrounding punctuation removed (an "@" and a
    /// possessive too), and whether a sentence or phrase ended after each.
    /// Links, e-mail addresses and file paths are skipped.
    private static func words(in text: String) -> [Word] {
        var result: [Word] = []
        for raw in text.split(whereSeparator: \.isWhitespace) {
            let token = String(raw)
            let lowered = token.lowercased()
            if lowered.contains("://") || lowered.hasPrefix("www.") || token.contains("/") || token.contains("\\") {
                result.append(Word(word: "", endsSentence: false, endsPhrase: true))
                continue
            }
            let trailing = token.reversed().prefix { !($0.isLetter || $0.isNumber) }
            let endsSentence = trailing.contains { ".!?".contains($0) }
            let endsPhrase = endsSentence || trailing.contains { ",;:)]\"\u{201D}".contains($0) }
            var word = token.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
            for suffix in ["'s", "\u{2019}s"] where word.hasSuffix(suffix) { word.removeLast(2) }
            // An e-mail address or a dotted name ("example.com") is not a term.
            if word.contains("@") || word.contains(where: { $0 == "." }) { word = "" }
            result.append(Word(word: word, endsSentence: endsSentence, endsPhrase: endsPhrase,
                               isHandle: token.hasPrefix("@") && !word.isEmpty))
        }
        return result
    }
}

// MARK: - The block Polish sees

enum ScreenContextPrompt {
    /// The conversation's end and the draft's end are what Polish sees;
    /// about 400 tokens in all, so each dictation's prompt stays short.
    static let maxConversationCharacters = 1_200
    static let maxDraftCharacters = 400
    static let maxSelectionCharacters = 200

    /// The names on screen given to Polish (`ScreenContextTerms.terms`).
    static let maxNames = 20
    static let maxTitleCharacters = 120

    /// Nil when there is nothing to show. `names`: the screen's terms.
    static func hint(from context: ScreenContext, names: [String] = []) -> PolishPrompt.ScreenHint? {
        let title = String(ScreenTextWalk.normalized(context.windowTitle ?? "").prefix(maxTitleCharacters))
        let conversation = tail(context.visibleText.joined(separator: "\n"), maxConversationCharacters)
        let draft = tail(ScreenTextWalk.normalized(context.draft), maxDraftCharacters)
        let selection = String(ScreenTextWalk.normalized(context.selection).prefix(maxSelectionCharacters))
        let names = Array(names.prefix(maxNames))
        guard !title.isEmpty || !names.isEmpty || !conversation.isEmpty || !draft.isEmpty || !selection.isEmpty else {
            return nil
        }
        return PolishPrompt.ScreenHint(windowTitle: title, names: names, conversation: conversation,
                                       draft: draft, selection: selection)
    }

    /// The last `limit` characters, starting at a line or word boundary.
    static func tail(_ text: String, _ limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        let end = String(trimmed.suffix(limit))
        let before = trimmed[trimmed.index(trimmed.endIndex, offsetBy: -limit - 1)]
        if before.isWhitespace { return end.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let cut = end.firstIndex(where: \.isNewline) ?? end.firstIndex(where: \.isWhitespace) {
            return String(end[end.index(after: cut)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return end
    }
}
