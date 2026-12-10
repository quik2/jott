import Foundation

/// How a dictation is shaped for the field it lands in (`PasteText.swift`).
enum PasteTextTests {
    static func run() {
        unreadFieldKeepsTodaysText()
        leadingSpace()
        lowercaseMidSentence()
        trailingSpace()
        selectionAndEmptyFields()
        namesFromTheTagger()
        richPasteHTML()
        terminals()
        preparedForEachKindOfApp()
        undoRecovery()
    }

    private static let none: (String) -> Bool = { _ in false }

    private static func join(_ text: String, before: String, after: String = "",
                             keeps: Set<String> = []) -> String {
        PasteJoin.join(text, edges: CursorEdges(before: before, after: after)) { keeps.contains($0) }
    }

    private static func unreadFieldKeepsTodaysText() {
        TestSupport.expectEqual(PasteJoin.join("Done.", edges: nil, keepsCapital: none), "Done. ")
        TestSupport.expectEqual(PasteJoin.join("Is it?", edges: nil, keepsCapital: none), "Is it? ")
        TestSupport.expectEqual(PasteJoin.join("Thanks", edges: nil, keepsCapital: none), "Thanks")
        TestSupport.expectEqual(PasteJoin.join("I'll be there.", edges: nil, keepsCapital: none), "I'll be there. ")
    }

    private static func leadingSpace() {
        // The reported bug: "Thanks" + a dictation ran together.
        TestSupport.expectEqual(join("I'll be there.", before: "Thanks"), " I'll be there. ")
        TestSupport.expectEqual(join("Two more.", before: "Room 4"), " two more. ")
        TestSupport.expectEqual(join("See you then.", before: "on it."), " See you then. ")
        TestSupport.expectEqual(join("See you then.", before: "Great!"), " See you then. ")
        TestSupport.expectEqual(join("Sounds good.", before: "(done)"), " Sounds good. ")
        TestSupport.expectEqual(join("Sounds good.", before: "Agreed:"), " Sounds good. ")
        // Already a space, a line break or an opening bracket: nothing added.
        TestSupport.expectEqual(join("See you then.", before: "on it. "), "See you then. ")
        TestSupport.expectEqual(join("See you then.", before: "on it.\n"), "See you then. ")
        TestSupport.expectEqual(join("Maybe.", before: "(", after: ")"), "Maybe.")
        TestSupport.expectEqual(join("Maya", before: "cc @"), "Maya")
        // A straight quote that closes a quotation takes a space after it;
        // one that opens a quotation does not.
        TestSupport.expectEqual(join("Then left.", before: "said \"hi\""), " Then left. ")
        TestSupport.expectEqual(join("Hi", before: "said \"", after: "\""), "Hi")
        // Text that starts with punctuation attaches to the word before it.
        TestSupport.expectEqual(join(", right?", before: "Tuesday"), ", right? ")
        // An inline mention (U+FFFC) counts as a word.
        TestSupport.expectEqual(join("Can you look?", before: "\u{FFFC}"), " can you look? ")
    }

    private static func lowercaseMidSentence() {
        TestSupport.expectEqual(join("Then we left.", before: "Thanks,"), " then we left. ")
        TestSupport.expectEqual(join("Then we left.", before: "Thanks, "), "then we left. ")
        TestSupport.expectEqual(join("The big one", before: "I want ", after: "."), "the big one")
        TestSupport.expectEqual(join("A quick note.", before: "and"), " a quick note. ")
        // Not mid-sentence: after a full stop, a question, a line break or nothing.
        TestSupport.expectEqual(join("Then we left.", before: "on it. "), "Then we left. ")
        TestSupport.expectEqual(join("Then we left.", before: "Ready?"), " Then we left. ")
        TestSupport.expectEqual(join("Then we left.", before: "Hi,\n"), "Then we left. ")
        TestSupport.expectEqual(join("Then we left.", before: ""), "Then we left. ")
        // Kept: I and its contractions, acronyms, capitals inside, digits.
        TestSupport.expectEqual(join("I think so.", before: "yes, "), "I think so. ")
        TestSupport.expectEqual(join("I'm in.", before: "ok "), "I'm in. ")
        TestSupport.expectEqual(join("I’ll check.", before: "sure "), "I’ll check. ")
        TestSupport.expectEqual(join("NASA called.", before: "so "), "NASA called. ")
        TestSupport.expectEqual(join("OK then.", before: "so "), "OK then. ")
        TestSupport.expectEqual(join("McKay is late.", before: "and "), "McKay is late. ")
        TestSupport.expectEqual(join("iPhone it is.", before: "so "), "iPhone it is. ")
        TestSupport.expectEqual(join("B2B deals.", before: "more "), "B2B deals. ")
        // Kept: Dictionary words and names on screen, possessive too.
        TestSupport.expectEqual(join("Jott does it.", before: "and ", keeps: ["Jott"]), "Jott does it. ")
        TestSupport.expectEqual(join("Maya's draft.", before: "see ", keeps: ["Maya"]), "Maya's draft. ")
        TestSupport.expectEqual(join("Maya's draft.", before: "see "), "maya's draft. ")
        // Only the first word changes.
        TestSupport.expectEqual(join("Then Maya left.", before: "and "), "then Maya left. ")
    }

    private static func trailingSpace() {
        // Before a word: a space, whatever the text ends with.
        TestSupport.expectEqual(join("very", before: "a ", after: "go"), "very ")
        TestSupport.expectEqual(join("Done.", before: "", after: "Ne"), "Done. ")
        TestSupport.expectEqual(join("big", before: "the ", after: "(s"), "big ")
        // Before a space or punctuation: nothing, not even after a full stop.
        TestSupport.expectEqual(join("very", before: "a ", after: " g"), "very")
        TestSupport.expectEqual(join("Done.", before: "", after: " N"), "Done.")
        TestSupport.expectEqual(join("Done.", before: "", after: "\nN"), "Done.")
        TestSupport.expectEqual(join("the end", before: "to ", after: "."), "the end")
        TestSupport.expectEqual(join("the end", before: "to ", after: ","), "the end")
        // At the end of the field: as before.
        TestSupport.expectEqual(join("Done.", before: "ok. "), "Done. ")
        TestSupport.expectEqual(join("done", before: "ok "), "done")
    }

    private static func selectionAndEmptyFields() {
        // An empty field.
        TestSupport.expectEqual(join("Hello there.", before: "", after: ""), "Hello there. ")
        // Replacing a selected word in the middle of a sentence ("a [big] dog").
        TestSupport.expectEqual(join("Small", before: "a ", after: " d"), "small")
        TestSupport.expectEqual(join("", before: "a", after: "b"), "")
    }

    private static func namesFromTheTagger() {
        TestSupport.expect(PasteNames.isName("Sarah", in: "Sarah, I'll get it done."), "Sarah is a name")
        TestSupport.expect(!PasteNames.isName("Okay", in: "Okay so the plan is this."), "Okay is not a name")
        TestSupport.expect(!PasteNames.isName("The", in: "The meeting moved."), "The is not a name")
        TestSupport.expectEqual(PasteNames.words(in: ["Maya Chen", "Orbitly"]), ["Maya", "Chen", "Orbitly"])
        let text = "Sarah, I'll get it done."
        let joined = PasteJoin.join(text, edges: CursorEdges(before: "Thanks", after: "")) {
            PasteNames.isName($0, in: text)
        }
        TestSupport.expectEqual(joined, " Sarah, I'll get it done. ")
    }

    private static func richPasteHTML() {
        TestSupport.expectEqual(RichPaste.html(for: "Just one line."), nil)
        TestSupport.expectEqual(RichPaste.html(for: "Line one\nline two"), nil)
        TestSupport.expectEqual(
            RichPaste.html(for: "Here's the plan:\n- Buy milk\n- Call Sam\n\nThanks!"),
            "<meta charset=\"utf-8\"><p>Here's the plan:</p><ul><li>Buy milk</li><li>Call Sam</li></ul><p>Thanks!</p>")
        TestSupport.expectEqual(
            RichPaste.html(for: "• one\n• two"),
            "<meta charset=\"utf-8\"><ul><li>one</li><li>two</li></ul>")
        TestSupport.expectEqual(
            RichPaste.html(for: "Hi Sam,\n\nFirst part.\nSame paragraph.\n\nBye"),
            "<meta charset=\"utf-8\"><p>Hi Sam,</p><p>First part.<br>Same paragraph.</p><p>Bye</p>")
        // Escaped; "@Name" stays plain text.
        TestSupport.expectEqual(
            RichPaste.html(for: "- a < b & c\n- ask @Maya"),
            "<meta charset=\"utf-8\"><ul><li>a &lt; b &amp; c</li><li>ask @Maya</li></ul>")
        // A dash inside a line or a minus sign is not a list.
        TestSupport.expectEqual(RichPaste.html(for: "It was -5 out\nso - yes"), nil)
    }

    private static func terminals() {
        TestSupport.expectEqual(TerminalPaste.oneLine("git status"), "git status")
        TestSupport.expectEqual(TerminalPaste.oneLine("first part\n\nsecond part\nthird"), "first part second part third")
        TestSupport.expectEqual(TerminalPaste.oneLine("a  \n  b"), "a b")
        TestSupport.expectEqual(TerminalPaste.oneLine("\nlead"), "lead")
    }

    private static func preparedForEachKindOfApp() {
        let list = "Plan:\n- one\n- two"
        let terminal = PreparedPaste.prepare("echo one.\n\necho two.", bundleIdentifier: "com.apple.Terminal",
                                             edges: CursorEdges(before: "x", after: "y"), keepsCapital: none)
        TestSupport.expectEqual(terminal, PreparedPaste(plain: "echo one. echo two. ", html: nil))
        let slack = PreparedPaste.prepare(list, bundleIdentifier: "com.tinyspeck.slackmacgap",
                                          edges: CursorEdges(before: "", after: ""), keepsCapital: none)
        TestSupport.expectEqual(slack.plain, list)
        TestSupport.expectEqual(slack.html, "<meta charset=\"utf-8\"><p>Plan:</p><ul><li>one</li><li>two</li></ul>")
        let textEdit = PreparedPaste.prepare(list, bundleIdentifier: "com.apple.TextEdit",
                                             edges: nil, keepsCapital: none)
        TestSupport.expectEqual(textEdit, PreparedPaste(plain: list, html: nil))
        let mail = PreparedPaste.prepare("Sounds good.", bundleIdentifier: "com.apple.mail",
                                         edges: CursorEdges(before: "Thanks", after: ""), keepsCapital: none)
        TestSupport.expectEqual(mail, PreparedPaste(plain: " sounds good. ", html: nil))
        // A list after other text on the same line: plain text, and a text
        // of several lines keeps its capital (it is not the rest of a sentence).
        let afterGreeting = PreparedPaste.prepare(list, bundleIdentifier: "com.apple.mail",
                                                  edges: CursorEdges(before: "Hi Sam,", after: ""), keepsCapital: none)
        TestSupport.expectEqual(afterGreeting, PreparedPaste(plain: " " + list, html: nil))
        // On a line of its own, or a field that could not be read: the list.
        for edges in [CursorEdges(before: "Hi Sam,\n", after: ""), CursorEdges(before: "Hi,\n\n  ", after: ""), nil] {
            let html = PreparedPaste.prepare(list, bundleIdentifier: "com.apple.mail", edges: edges, keepsCapital: none).html
            TestSupport.expect(html?.contains("<ul>") == true, "a list on its own line: \(String(describing: edges))")
        }
        TestSupport.expect(AppKindTable.rendersRichPaste("com.google.Chrome"), "Chrome renders rich paste")
        TestSupport.expect(!AppKindTable.rendersRichPaste("com.apple.Terminal"), "Terminal does not")
        TestSupport.expect(!AppKindTable.rendersRichPaste(nil), "no app: plain")
    }

    private static func undoRecovery() {
        var recovery = UndoRecovery()
        // Nothing pasted yet.
        TestSupport.expectEqual(recovery.takeRuleText(at: 1), nil)

        // A polished paste, undone, then "Paste last dictation": the rule text, once.
        recovery.pasted(ruleText: "um so yeah", at: 100, process: 7)
        TestSupport.expectEqual(recovery.takeRuleText(at: 101), nil)  // not undone yet
        recovery.undoPressed(at: 105, frontmostProcess: 7)
        TestSupport.expectEqual(recovery.takeRuleText(at: 110), "um so yeah")
        TestSupport.expectEqual(recovery.takeRuleText(at: 111), nil)

        // ⌘Z in another app, or too late, does not count.
        recovery.pasted(ruleText: "raw", at: 200, process: 7)
        recovery.undoPressed(at: 201, frontmostProcess: 8)
        TestSupport.expectEqual(recovery.takeRuleText(at: 202), nil)
        recovery.undoPressed(at: 200 + UndoRecovery.window + 1, frontmostProcess: 7)
        TestSupport.expectEqual(recovery.takeRuleText(at: 262), nil)

        // The shortcut too long after the undo: the polished text as usual.
        recovery.pasted(ruleText: "raw", at: 300, process: 7)
        recovery.undoPressed(at: 301, frontmostProcess: 7)
        TestSupport.expectEqual(recovery.takeRuleText(at: 301 + UndoRecovery.window + 1), nil)

        // A paste Polish did not change, or a later paste, clears it.
        recovery.pasted(ruleText: "raw", at: 400, process: 7)
        recovery.pasted(ruleText: nil, at: 401, process: 7)
        recovery.undoPressed(at: 402, frontmostProcess: 7)
        TestSupport.expectEqual(recovery.takeRuleText(at: 403), nil)
    }
}
