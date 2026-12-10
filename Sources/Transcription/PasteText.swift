import Foundation
import NaturalLanguage

// How a dictation's text is shaped for the place it is pasted into, right
// before ⌘V (docs/DESIGN.md, "Pasting"). Pure and tested; the app reads the
// characters around the cursor (`ScreenContextReader.readCursorEdges`) and
// hands them in.

/// The characters right around the cursor in the field a paste goes into:
/// a few before the cursor (or the selection's start) and one or two after
/// it (or the selection's end). "" at the start or end of the field.
struct CursorEdges: Equatable, Sendable {
    var before: String
    var after: String

    /// How many characters are read on each side. A few before, so a space
    /// typed after a comma still shows the comma.
    static let readBefore = 8
    static let readAfter = 2
}

/// Joins a dictation to the text already in the field, the way a person
/// typing it would: a space between words, a lower-case first word in the
/// middle of a sentence, and no space jammed in front of punctuation.
enum PasteJoin {
    /// The field could not be read (many terminals, apps without
    /// Accessibility text): what Jott has always typed, a space after a
    /// sentence ending in ".", "!" or "?" so the next dictation does not run
    /// into it.
    static func unread(_ text: String) -> String {
        guard let last = text.last, ".!?".contains(last) else { return text }
        return text + " "
    }

    /// `keepsCapital` says whether a capitalised first word must stay as it
    /// is (a Dictionary word, a name on screen or in the text); it is only
    /// asked in the middle of a sentence, and never for text of several
    /// lines (a message of its own, not the rest of a sentence). `edges`
    /// nil: the field could not be read, and the text is typed as it always was.
    static func join(_ text: String, edges: CursorEdges?, keepsCapital: (String) -> Bool) -> String {
        guard let edges else { return unread(text) }
        guard !text.isEmpty else { return text }
        var result = text
        if !text.contains(where: \.isNewline), isMidSentence(before: edges.before), let lowered = lowercasingFirstWord(of: result, keepsCapital: keepsCapital) {
            result = lowered
        }
        if needsSpaceBetween(edges.before, and: result) {
            result = " " + result
        }
        if let next = edges.after.first {
            // Right before more text: a space only if that text is a word.
            if startsWord(next), let last = result.last, !last.isWhitespace {
                result += " "
            }
        } else {
            // At the end of the field: as before.
            result = unread(result)
        }
        return result
    }

    // MARK: - The rules

    /// Punctuation that ends what comes before it, so a word may follow
    /// after a space ("done.", "yes,", "(this)", "it’s 50%").
    private static let closingPunctuation: Set<Character> = [".", ",", "!", "?", ";", ":", ")", "]", "}", "”", "’", "…", "%"]

    /// Punctuation that attaches to the word before it: never a space in
    /// front of it.
    private static let attachingPunctuation: Set<Character> = closingPunctuation.union(["'", "\""])

    /// A letter, a digit, or an inline object (a mention or an image, which
    /// Accessibility shows as U+FFFC).
    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "\u{FFFC}"
    }

    /// The text after the cursor begins a word (or a bracket or quote that
    /// opens one), so the paste needs a space before it.
    private static func startsWord(_ character: Character) -> Bool {
        if character.isWhitespace || attachingPunctuation.contains(character) { return false }
        return isWordCharacter(character) || "([{“‘@#$".contains(character)
    }

    private static func needsSpaceBetween(_ before: String, and text: String) -> Bool {
        guard let previous = before.last, let first = text.first else { return false }
        if first.isWhitespace || attachingPunctuation.contains(first) { return false }
        if isWordCharacter(previous) || closingPunctuation.contains(previous) { return true }
        // A straight quote closes a quotation when it follows a word or
        // punctuation (`said "hi"`), and opens one after a space (`said "`).
        if previous == "\"" || previous == "'" {
            let earlier = before.dropLast().last
            return earlier.map { isWordCharacter($0) || closingPunctuation.contains($0) } ?? false
        }
        return false
    }

    /// Nothing but spaces between the start of the line (or field) and the cursor.
    static func startsLine(before: String) -> Bool {
        guard let last = before.last(where: { $0 != " " && $0 != "\t" && $0 != "\u{00A0}" }) else { return true }
        return last.isNewline
    }

    /// In the middle of a sentence: the last thing before the cursor (spaces
    /// aside, not line breaks) is a word or a comma.
    static func isMidSentence(before: String) -> Bool {
        guard let last = before.last(where: { $0 != " " && $0 != "\t" && $0 != "\u{00A0}" }) else { return false }
        return isWordCharacter(last) || last == "," || last == ";"
    }

    /// The text with its first word in lower case, or nil when it stays as
    /// it is: already lower case, "I" and its contractions, an acronym or a
    /// word with capitals inside ("NASA", "iPhone", "McKay"), a word with
    /// digits, or one `keepsCapital` keeps.
    static func lowercasingFirstWord(of text: String, keepsCapital: (String) -> Bool) -> String? {
        guard let start = text.firstIndex(where: { !$0.isWhitespace }) else { return nil }
        let tail = text[start...]
        let end = tail.firstIndex(where: { !($0.isLetter || $0.isNumber || $0 == "'" || $0 == "’" || $0 == "-") }) ?? tail.endIndex
        let word = String(tail[..<end])
        guard let first = word.first, first.isUppercase else { return nil }
        let letters = word.dropFirst().filter(\.isLetter)
        guard letters.allSatisfy(\.isLowercase), !word.contains(where: \.isNumber) else { return nil }
        let bare = word.split(whereSeparator: { $0 == "'" || $0 == "’" }).first.map(String.init) ?? word
        if bare == "I" { return nil }
        if keepsCapital(word) || keepsCapital(bare) { return nil }
        return String(text[..<start]) + first.lowercased() + text[text.index(after: start)...]
    }
}

/// Names in the dictated text itself, from Apple's on-device tagger: "Sarah"
/// in "Sarah, I'll be there" stays capitalised wherever it is pasted.
enum PasteNames {
    static func isName(_ word: String, in text: String) -> Bool {
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var found = false
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
                             options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, range in
            if let tag, [.personalName, .placeName, .organizationName].contains(tag),
               text[range].split(separator: " ").contains(where: { $0 == word }) {
                found = true
                return false
            }
            return true
        }
        return found
    }

    /// The words of the Dictionary's terms and of the names on screen, each
    /// kept as written ("Maya Chen" gives "Maya" and "Chen").
    static func words(in terms: [String]) -> Set<String> {
        Set(terms.flatMap { $0.split(whereSeparator: { $0.isWhitespace }).map(String.init) })
    }
}

/// An HTML version of a dictation with lists or paragraphs, put on the
/// pasteboard next to the plain text for apps that render rich paste
/// (`AppKindTable.rendersRichPaste`): there "- " lines become a real list.
/// No styles, so the text takes the app's own font.
enum RichPaste {
    /// nil when the text has no list lines and no paragraph breaks: then the
    /// plain text says it all.
    static func html(for text: String) -> String? {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let hasList = lines.contains { listItem($0) != nil }
        let hasParagraphs = lines.dropFirst().dropLast().contains { $0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard hasList || hasParagraphs else { return nil }

        var blocks: [String] = []
        var paragraph: [String] = []
        var items: [String] = []
        func flushParagraph() {
            if !paragraph.isEmpty { blocks.append("<p>" + paragraph.map(escaped).joined(separator: "<br>") + "</p>") }
            paragraph = []
        }
        func flushList() {
            if !items.isEmpty { blocks.append("<ul>" + items.map { "<li>" + escaped($0) + "</li>" }.joined() + "</ul>") }
            items = []
        }
        for line in lines {
            if let item = listItem(line) {
                flushParagraph()
                items.append(item)
            } else if line.trimmingCharacters(in: .whitespaces).isEmpty {
                flushParagraph()
                flushList()
            } else {
                flushList()
                paragraph.append(line.trimmingCharacters(in: .whitespaces))
            }
        }
        flushParagraph()
        flushList()
        return "<meta charset=\"utf-8\">" + blocks.joined()
    }

    /// A line starting with "- " or "• " (after any indent): its text.
    private static func listItem(_ line: String) -> String? {
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        for marker in ["- ", "• "] where trimmed.hasPrefix(marker) {
            let item = trimmed.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
            return item.isEmpty ? nil : item
        }
        return nil
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

/// Text for a terminal: one line. A shell without bracketed paste runs each
/// line as it arrives, so a line break would run half a dictation.
enum TerminalPaste {
    static func oneLine(_ text: String) -> String {
        guard text.contains(where: \.isNewline) else { return text }
        var result = ""
        var pendingSpace = false
        for character in text {
            if character.isWhitespace {
                pendingSpace = true
            } else {
                if pendingSpace, !result.isEmpty { result.append(" ") }
                pendingSpace = false
                result.append(character)
            }
        }
        return result
    }
}

/// "Get my words back": after ⌘Z takes back a polished paste, "Paste last
/// dictation" types the rule-cleaned text (what Jott types with Polish off)
/// instead. Times are seconds on one clock (the app uses system uptime).
struct UndoRecovery: Equatable {
    /// How long after the paste ⌘Z counts, and how long after ⌘Z the
    /// shortcut still brings the rule-cleaned text.
    static let window: TimeInterval = 60

    private struct Paste: Equatable {
        let ruleText: String
        let at: TimeInterval
        let process: Int32?
    }
    private var paste: Paste?
    private var undoneAt: TimeInterval?

    /// A text was pasted. `ruleText` is its rule-cleaned version when Polish
    /// changed it, nil otherwise (then there is nothing to bring back).
    mutating func pasted(ruleText: String?, at time: TimeInterval, process: Int32?) {
        paste = ruleText.map { Paste(ruleText: $0, at: time, process: process) }
        undoneAt = nil
    }

    /// ⌘Z went to `frontmostProcess`.
    mutating func undoPressed(at time: TimeInterval, frontmostProcess: Int32?) {
        guard let paste, time >= paste.at, time - paste.at <= Self.window else { return }
        if let process = paste.process, process != frontmostProcess { return }
        undoneAt = time
    }

    /// What "Paste last dictation" types now instead of the last text, once:
    /// the rule-cleaned text, if the polished paste was undone within the window.
    mutating func takeRuleText(at time: TimeInterval) -> String? {
        guard let paste, let undoneAt, time >= undoneAt, time - undoneAt <= Self.window else { return nil }
        self.paste = nil
        self.undoneAt = nil
        return paste.ruleText
    }
}

/// What one paste puts on the pasteboard: the plain text, and for an app
/// that renders rich paste an HTML version when the text has lists or
/// paragraphs.
struct PreparedPaste: Equatable {
    let plain: String
    let html: String?

    /// `edges` nil: the field was not read (or could not be), and the text is
    /// joined as Jott always did. A terminal gets one line and is never read.
    static func prepare(_ text: String, bundleIdentifier: String?, edges: CursorEdges?,
                        keepsCapital: (String) -> Bool) -> PreparedPaste {
        if AppKindTable.isTerminal(bundleIdentifier) {
            return PreparedPaste(plain: PasteJoin.unread(TerminalPaste.oneLine(text)), html: nil)
        }
        let plain = PasteJoin.join(text, edges: edges, keepsCapital: keepsCapital)
        // A list or paragraphs only on a line of their own: pasted after
        // other text on the same line, the first block would run into it.
        let startsLine = edges.map { PasteJoin.startsLine(before: $0.before) } ?? true
        let html = AppKindTable.rendersRichPaste(bundleIdentifier) && startsLine ? RichPaste.html(for: plain) : nil
        return PreparedPaste(plain: plain, html: html)
    }
}
