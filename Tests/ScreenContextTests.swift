import Foundation

/// "Use what's on screen": the bounded walk over a fake Accessibility tree,
/// the names for Whisper's prompt, the hint Polish sees, what is never
/// read, and that nothing of it reaches history.
/// Made-up text only.
enum ScreenContextTests {
    static func run() {
        walkKeepsReadingOrder()
        walkPrefersBottomWhenCut()
        walkSkipsSecureFieldsAndControls()
        walkStopsAtLimitsAndDeadline()
        policy()
        termsFindNames()
        termsSkipOrdinaryWords()
        termsRanking()
        whisperVocabulary()
        promptedScreenTerms()
        polishBlock()
        messagesTranscript()
        nothingReachesHistory()
    }

    // MARK: - A fake tree

    final class FakeNode: ScreenTreeNode {
        let role: String?
        let subrole: String?
        let value: String?
        let kids: [FakeNode]
        var identifier: String?
        var description: String?
        var span: ClosedRange<Double>?
        /// Every element whose value the walk asked for.
        static var valuesRead: [String] = []
        static var visited = 0

        init(_ role: String?, subrole: String? = nil, _ value: String? = nil, _ kids: [FakeNode] = [],
             identifier: String? = nil, description: String? = nil, span: ClosedRange<Double>? = nil) {
            self.role = role
            self.subrole = subrole
            self.value = value
            self.kids = kids
            self.identifier = identifier
            self.description = description
            self.span = span
        }

        func label() -> String? { description }
        func horizontalSpan() -> ClosedRange<Double>? { span }

        func text() -> String? {
            if let value { Self.valuesRead.append(value) }
            return value
        }

        func children() -> [FakeNode] {
            Self.visited += 1
            return kids
        }
    }

    private static func text(_ value: String) -> FakeNode { FakeNode("AXStaticText", value) }
    private static func group(_ kids: [FakeNode]) -> FakeNode { FakeNode("AXGroup", nil, kids) }

    /// A chat window: a sidebar, a header, messages and the compose field.
    private static func chatWindow(messages: Int = 3) -> FakeNode {
        var rows: [FakeNode] = []
        for index in 1...messages {
            rows.append(group([text("Maya Chen"), group([text("Message number \(index) about Quellix.")])]))
        }
        return FakeNode("AXWindow", nil, [
            group([text("Channels"), text("general"), text("design-review")]),
            group([
                FakeNode("AXHeading", nil, [text("design-review")]),
                group(rows),
                FakeNode("AXTextArea", "draft so far"),
                FakeNode("AXButton", nil, [text("Send")]),
            ]),
        ])
    }

    // MARK: - Walk

    private static func walkKeepsReadingOrder() {
        let pieces = ScreenTextWalk.visibleText(root: chatWindow(messages: 2), draft: "draft so far")
        TestSupport.expectEqual(pieces, [
            "Channels", "general", "design-review",  // the heading repeats the last line: kept once
            "Maya Chen", "Message number 1 about Quellix.", "Maya Chen", "Message number 2 about Quellix.",
        ])
        // Whitespace is tidied, line breaks kept.
        TestSupport.expectEqual(ScreenTextWalk.normalized("  a   b \n\n c  "), "a b\nc")
    }

    private static func walkPrefersBottomWhenCut() {
        var limits = ScreenTextWalk.Limits()
        limits.maxCharacters = 80
        let pieces = ScreenTextWalk.visibleText(root: chatWindow(messages: 6), limits: limits)
        TestSupport.expectEqual(pieces.last, "draft so far")
        TestSupport.expect(pieces.contains("Message number 6 about Quellix."), "the newest message is kept")
        TestSupport.expect(!pieces.contains("Message number 1 about Quellix."), "the oldest is cut")
        TestSupport.expect(!pieces.contains("Channels"), "the sidebar is cut first")
        TestSupport.expect(pieces.reduce(0) { $0 + $1.count } <= 80, "within the limit")
        // One long piece is cut to its end.
        limits = ScreenTextWalk.Limits()
        limits.maxPieceCharacters = 10
        TestSupport.expectEqual(ScreenTextWalk.visibleText(root: group([text("0123456789abcdef")]), limits: limits),
                                ["6789abcdef"])
    }

    private static func walkSkipsSecureFieldsAndControls() {
        FakeNode.valuesRead = []
        let root = group([
            FakeNode("AXSecureTextField", "hunter2", [text("inside secure")]),
            FakeNode("AXTextField", subrole: "AXSecureTextField", "s3cret"),
            FakeNode("AXButton", nil, [text("Click me")]),
            FakeNode("AXMenuItem", "Quit"),
            text("kept"),
        ])
        TestSupport.expectEqual(ScreenTextWalk.visibleText(root: root), ["kept"])
        TestSupport.expectEqual(FakeNode.valuesRead, ["kept"])  // a secure value is never even asked for
        // A text element's children repeat its text and are not walked.
        let field = FakeNode("AXTextArea", "body", [text("body")])
        TestSupport.expectEqual(ScreenTextWalk.visibleText(root: group([field])), ["body"])
        // Adjacent repeats and the draft are dropped.
        TestSupport.expectEqual(ScreenTextWalk.visibleText(root: group([text("a"), text("a"), text("mine")]), draft: "mine"),
                                ["a"])
    }

    private static func walkStopsAtLimitsAndDeadline() {
        var limits = ScreenTextWalk.Limits()
        limits.maxNodes = 5
        FakeNode.visited = 0
        _ = ScreenTextWalk.visibleText(root: chatWindow(messages: 50), limits: limits)
        TestSupport.expect(FakeNode.visited <= 5, "at most maxNodes elements opened")
        limits = ScreenTextWalk.Limits()
        limits.maxDepth = 1
        TestSupport.expectEqual(ScreenTextWalk.visibleText(root: group([group([text("deep")]), text("shallow")]), limits: limits),
                                ["shallow"])
        var calls = 0
        let none = ScreenTextWalk.visibleText(root: chatWindow(), pastDeadline: { calls += 1; return calls > 3 })
        TestSupport.expect(none.count <= 3, "the deadline stops the walk")
        TestSupport.expectEqual(ScreenTextWalk.visibleText(root: chatWindow(), pastDeadline: { true }), [])
    }

    // MARK: - Policy

    private static func policy() {
        let own = "com.example.jot"
        TestSupport.expect(ScreenContextPolicy.allows(bundleIdentifier: "com.tinyspeck.slackmacgap", ownBundleIdentifier: own),
                           "an ordinary app is read")
        for denied in ["com.1password.1password", "com.bitwarden.desktop", "com.apple.keychainaccess",
                       "com.apple.Passwords", "COM.APPLE.PASSWORDS"] {
            TestSupport.expect(!ScreenContextPolicy.allows(bundleIdentifier: denied, ownBundleIdentifier: own),
                               "\(denied) is never read")
        }
        TestSupport.expect(!ScreenContextPolicy.allows(bundleIdentifier: own, ownBundleIdentifier: own), "never Jott")
        TestSupport.expect(!ScreenContextPolicy.allows(bundleIdentifier: own + ".acceptance-target", ownBundleIdentifier: own),
                           "never Jott's own helper windows")
        TestSupport.expect(!ScreenContextPolicy.allows(bundleIdentifier: nil, ownBundleIdentifier: own), "no identifier, no read")
        TestSupport.expect(ScreenContextPolicy.isSecure(role: "AXSecureTextField", subrole: nil), "secure role")
        TestSupport.expect(ScreenContextPolicy.isSecure(role: "AXTextField", subrole: "AXSecureTextField"), "secure subrole")
        TestSupport.expect(!ScreenContextPolicy.isSecure(role: "AXTextField", subrole: nil), "plain field")
        let defaults = UserDefaults(suiteName: "ScreenContextTests")!
        defaults.removePersistentDomain(forName: "ScreenContextTests")
        TestSupport.expect(ScreenContextPolicy.isEnabled(defaults), "on by default")
        defaults.set(false, forKey: ScreenContextPolicy.enabledKey)
        TestSupport.expect(!ScreenContextPolicy.isEnabled(defaults), "off when switched off")
        defaults.removePersistentDomain(forName: "ScreenContextTests")
    }

    // MARK: - Terms

    private static func termsFindNames() {
        let found = ScreenContextTerms.candidates(
            in: "Did you ask Priya about the GitHub issue? Ping @dkowalski and check the M4 build on macOS for GPT-5.")
        TestSupport.expectEqual(found, ["Priya", "GitHub", "dkowalski", "M4", "macOS", "GPT-5"])
        // A short line of capitalised words is a label: an author or a channel.
        TestSupport.expectEqual(ScreenContextTerms.candidates(in: "Maya Chen"), ["Maya Chen"])
        TestSupport.expectEqual(ScreenContextTerms.candidates(in: "Talk to Maya Chen, then Arjun."), ["Maya Chen", "Arjun"])
        TestSupport.expectEqual(ScreenContextTerms.candidates(in: "Ana's draft is with QA"), ["QA"])
    }

    private static func termsSkipOrdinaryWords() {
        // Sentence starts, stop words, times, links and addresses are not terms.
        TestSupport.expectEqual(ScreenContextTerms.candidates(
            in: "Sure. Thanks for the notes. Meet at 3pm Monday, see https://example.com/Path or mail ana@example.com."), [])
        // Capitalised here but written in lower case elsewhere on screen: an ordinary word.
        TestSupport.expectEqual(ScreenContextTerms.candidates(in: "we hit the Cache again", lowercaseWords: ["cache"]), [])
        TestSupport.expectEqual(ScreenContextTerms.candidates(in: "Reply"), [])
        // Shouting is not a row of acronyms; an acronym among ordinary words is.
        TestSupport.expectEqual(ScreenContextTerms.candidates(in: "THIS IS SO IMPORTANT"), [])
        TestSupport.expectEqual(ScreenContextTerms.candidates(in: "ship it after QA signs off"), ["QA"])
    }

    private static func termsRanking() {
        let context = ScreenContext(
            appName: "Chat", windowTitle: "Orbitly launch",
            draft: "sounds good, I'll tell Ines",
            visibleText: ["ping Arjun later", "Maya Chen", "Can we move the Orbitly demo?", "Maya Chen", "Also loop in Teodor and Zephyrine",
                          "Yes, Teodor said fine"])
        let terms = ScreenContextTerms.terms(in: context, excluding: ["zephyrine"])
        TestSupport.expectEqual(terms.first, "Orbitly")  // title, and a message: seen most
        TestSupport.expect(terms.contains("Maya Chen") && terms.contains("Teodor") && terms.contains("Ines"), "names found: \(terms)")
        TestSupport.expect(!terms.contains("Zephyrine"), "the Dictionary already has it")
        TestSupport.expect(terms.firstIndex(of: "Teodor")! < terms.firstIndex(of: "Arjun")!, "seen twice before seen once")
        TestSupport.expectEqual(ScreenContextTerms.terms(in: context, limit: 2).count, 2)
        // A first name alone adds nothing once the full name is a term.
        let named = ScreenContextTerms.terms(in: ScreenContext(draft: "Hi Maya,", visibleText: ["Maya Chen", "Priya"]))
        TestSupport.expect(named.contains("Maya Chen") && !named.contains("Maya") && named.contains("Priya"), "\(named)")
        TestSupport.expectEqual(ScreenContextTerms.terms(in: ScreenContext()), [])
    }

    private static func whisperVocabulary() {
        TestSupport.expectEqual(ScreenContextTerms.whisperVocabulary(dictionary: "Jott, Quellix", screenTerms: []), "Jott, Quellix")
        let merged = ScreenContextTerms.whisperVocabulary(dictionary: "Jott, Quellix", screenTerms: ["Maya Chen", "Orbitly"])
        TestSupport.expectEqual(WhisperSettings.vocabularyTerms(fromVocabulary: merged), ["Jott", "Quellix", "Maya Chen", "Orbitly"])
        TestSupport.expectEqual(WhisperSettings.initialPrompt(fromVocabulary: merged),
                                "I talked about Jott, Quellix, Maya Chen and Orbitly.")
        TestSupport.expectEqual(ScreenContextTerms.whisperVocabulary(dictionary: "", screenTerms: ["Orbitly"]), "Orbitly")
        // At most ten from the screen, and the Dictionary always first: a
        // full Dictionary leaves no room rather than losing its own words.
        let many = (1...30).map { "Name\($0)X" }
        let terms = WhisperSettings.vocabularyTerms(fromVocabulary:
            ScreenContextTerms.whisperVocabulary(dictionary: "Jott", screenTerms: many))
        TestSupport.expectEqual(terms.count, 1 + ScreenContextTerms.maxWhisperTerms)
        let fullDictionary = (1...WhisperSettings.maxVocabularyTerms).map { "Word\($0)" }.joined(separator: "\n")
        let kept = WhisperSettings.vocabularyTerms(fromVocabulary:
            ScreenContextTerms.whisperVocabulary(dictionary: fullDictionary, screenTerms: ["Orbitly"]))
        TestSupport.expectEqual(kept, JotVocabulary.words(in: fullDictionary))
    }

    /// History's "From screen" line: only the screen's terms that reached
    /// the prompt, never the Dictionary's, never past the prompt's limits.
    private static func promptedScreenTerms() {
        TestSupport.expectEqual(ScreenContextTerms.promptedScreenTerms(dictionary: "Jott", screenTerms: []), [])
        TestSupport.expectEqual(ScreenContextTerms.promptedScreenTerms(dictionary: "Jott, Quellix",
                                                                       screenTerms: ["Maya Chen", "Orbitly"]),
                                ["Maya Chen", "Orbitly"])
        let many = (1...30).map { "Name\($0)X" }
        TestSupport.expectEqual(ScreenContextTerms.promptedScreenTerms(dictionary: "Jott", screenTerms: many).count,
                                ScreenContextTerms.maxWhisperTerms)
        let fullDictionary = (1...WhisperSettings.maxVocabularyTerms).map { "Word\($0)" }.joined(separator: "\n")
        TestSupport.expectEqual(ScreenContextTerms.promptedScreenTerms(dictionary: fullDictionary,
                                                                       screenTerms: ["Orbitly"]), [])
    }

    // MARK: - Polish

    private static func polishBlock() {
        TestSupport.expect(ScreenContextPrompt.hint(from: ScreenContext(appName: "Chat")) == nil, "nothing, no block")
        let long = (1...400).map { "word\($0)" }.joined(separator: " ")
        let hint = ScreenContextPrompt.hint(from: ScreenContext(
            appName: "Chat", visibleText: ["old line", long, "Latest: see you at the Orbitly demo"]))!
        TestSupport.expect(hint.conversation.count <= ScreenContextPrompt.maxConversationCharacters, "conversation trimmed")
        TestSupport.expect(hint.conversation.hasSuffix("see you at the Orbitly demo"), "the end is kept")
        TestSupport.expect(!hint.conversation.hasPrefix("ord"), "cut at a word boundary")
        TestSupport.expectEqual(ScreenContextPrompt.tail("alpha beta gamma", 11), "beta gamma")
        TestSupport.expectEqual(ScreenContextPrompt.tail("alpha beta gamma", 8), "gamma")
        TestSupport.expectEqual(ScreenContextPrompt.tail("alpha", 8), "alpha")

        // The window's title and the screen's names go with it.
        let titled = ScreenContextPrompt.hint(from: ScreenContext(appName: "Chat", windowTitle: "#launch"),
                                              names: ["Maya Chen", "Orbitly"])
        TestSupport.expectEqual(titled, PolishPrompt.ScreenHint(windowTitle: "#launch", names: ["Maya Chen", "Orbitly"]))
        TestSupport.expect(ScreenContextPrompt.hint(from: ScreenContext(appName: "Chat"), names: ["Orbitly"]) != nil,
                           "names alone are worth a block")
        let many = ScreenContextPrompt.hint(from: ScreenContext(appName: "Chat"), names: (1...50).map { "Name\($0)" })
        TestSupport.expectEqual(many?.names.count, ScreenContextPrompt.maxNames)
    }

    // MARK: - Who said what (Messages)

    /// A Messages window as macOS 26 shows it: the transcript, a group per
    /// message ("<sender>, <text>, <time>") with its text inside, the
    /// user's own messages on the right.
    private static func messagesWindow(spans: Bool = true) -> FakeNode {
        func bubble(_ text: String, sender: String?, right: Bool) -> FakeNode {
            let span: ClosedRange<Double>? = spans ? (right ? 600...780 : 220...420) : nil
            return FakeNode("AXGroup", nil, [FakeNode("AXTextArea", text, identifier: "CKBalloonTextView", span: span)],
                            description: sender.map { "\($0), \(text), 9:41 PM" })
        }
        let transcript = FakeNode("AXGroup", nil, [
            bubble("are u still coming tonight", sender: "Maya Chen", right: false),
            FakeNode("AXGroup", nil, [FakeNode("AXImage")], description: "Maya Chen, Image, 9:42 PM"),
            bubble("Yeah what time", sender: nil, right: true),
            bubble("we're getting there at 7", sender: "Maya Chen", right: false),
        ], identifier: MessagesTranscript.identifier, span: spans ? 200...800 : nil)
        return FakeNode("AXWindow", nil, [
            group([text("Conversations"), text("Maya Chen")]),
            group([transcript, FakeNode("AXTextArea", "draft so far")]),
        ])
    }

    private static func messagesTranscript() {
        let read = ScreenTextWalk.read(root: messagesWindow(), draft: "draft so far")
        TestSupport.expectEqual(read.conversation, [
            ConversationLine(speaker: .them("Maya Chen"), text: "are u still coming tonight"),
            ConversationLine(speaker: .me, text: "Yeah what time"),
            ConversationLine(speaker: .them("Maya Chen"), text: "we're getting there at 7"),
        ])
        // The messages are the window's text too, with the sender's name for Whisper.
        TestSupport.expect(read.visibleText.contains("we're getting there at 7"), "messages kept as text")
        TestSupport.expect(read.visibleText.contains("Maya Chen"), "the sender's name kept")
        TestSupport.expectEqual(ConversationLine(speaker: .them(nil), text: "hi").labeled, "Them: hi")

        // Polish sees who said what, newest last.
        let hint = ScreenContextPrompt.hint(from: ScreenContext(appName: "Messages", visibleText: read.visibleText,
                                                                conversation: read.conversation))!
        TestSupport.expect(hint.labeled, "a labeled conversation")
        TestSupport.expectEqual(hint.conversation,
                                "Maya Chen: are u still coming tonight\nMe: Yeah what time\nMaya Chen: we're getting there at 7")
        let block = PolishPrompt.contextBlock(PolishPrompt.Context(screen: hint))!
        TestSupport.expect(block.contains("(\"Me\" is the user)"), "the block says who Me is")

        // No side can be told: no speakers, the window's text as before.
        let unsided = ScreenTextWalk.read(root: messagesWindow(spans: false))
        TestSupport.expect(unsided.conversation.isEmpty, "no sides, no conversation")
        TestSupport.expect(unsided.visibleText.contains("Yeah what time"), "the text is still read")

        // The description's sender only with three parts or more.
        TestSupport.expectEqual(MessagesTranscript.sender(in: "Leo, see you there, Yesterday"), "Leo")
        TestSupport.expectEqual(MessagesTranscript.sender(in: "Image"), nil)
        TestSupport.expectEqual(MessagesTranscript.side(of: 600...780, in: 200...800), .right)
        TestSupport.expectEqual(MessagesTranscript.side(of: 220...420, in: 200...800), .left)
    }

    // MARK: - History

    /// The history row holds only the item's own fields, and the item has
    /// no place for screen text: the vocabulary column gets the Dictionary,
    /// never the prompt with names from the screen, and the context-era
    /// columns stay empty.
    private static func nothingReachesHistory() {
        let rowFields = Set(Mirror(reflecting: PipelineHistoryRow(item: PipelineHistoryItem(
            timestamp: Date(), rawTranscript: "", cleanedTranscript: "", status: "", timings: "",
            customVocabulary: ""))).children.compactMap(\.label))
        TestSupport.expectEqual(rowFields, ["id", "timestamp", "rawTranscript", "postProcessedTranscript",
                                            "postProcessingStatus", "debugStatus", "customVocabulary", "audioFileName",
                                            "contextAppName", "contextBundleIdentifier"])
        let itemFields = Set(Mirror(reflecting: PipelineHistoryItem(
            timestamp: Date(), rawTranscript: "", cleanedTranscript: "", status: "", timings: "",
            customVocabulary: "")).children.compactMap(\.label))
        TestSupport.expect(itemFields.isDisjoint(with: ["screen", "screenContext", "context", "visibleText", "windowTitle"]),
                           "no screen field in history items: \(itemFields)")
        TestSupport.expect(!(ScreenContext.self is any Encodable.Type), "a screen context cannot be encoded")
    }
}
