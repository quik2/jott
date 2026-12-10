import Foundation

/// Names by exact substring, so the very casual rule is deterministic in tests.
private struct FakeNames: NameRecognizing {
    let names: [String]
    func nameRanges(in text: String) -> [Range<String.Index>] {
        names.compactMap { text.range(of: $0) }
    }
}

enum StyleRulesTests {
    private static let none = FakeNames(names: [])

    /// Applies a style and checks the words survived unchanged.
    private static func styled(
        _ style: DictationStyle,
        _ text: String,
        dictionary: [String] = [],
        names: [String] = [],
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> String {
        let result = StyleRules.apply(style, to: text, dictionary: dictionary, names: FakeNames(names: names))
        TestSupport.expect(StyleRules.sameWords(text, result), "Words changed: \(text) -> \(result)", file: file, line: line)
        return result
    }

    private static func check(
        _ text: String,
        casual: String,
        veryCasual: String,
        dictionary: [String] = [],
        names: [String] = [],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        TestSupport.expectEqual(styled(.formal, text, dictionary: dictionary, names: names), text, file: file, line: line)
        TestSupport.expectEqual(styled(.casual, text, dictionary: dictionary, names: names), casual, file: file, line: line)
        TestSupport.expectEqual(styled(.veryCasual, text, dictionary: dictionary, names: names), veryCasual, file: file, line: line)
    }

    static func run() {
        referenceSentence()
        oneWord()
        endings()
        abbreviations()
        pronounI()
        acronyms()
        dictionaryWords()
        names()
        numbers()
        quotesAndParentheses()
        addresses()
        paragraphs()
        emptyAndWhitespace()
        emojiAndNonEnglish()
        openers()
        wordGuard()
        shapes()
        appKinds()
        styleStorage()
        timingsSummary()
    }

    private static func referenceSentence() {
        check(
            StyleRules.exampleSentence,
            casual: "Hey are you free for lunch tomorrow? Let's do 12 if that works for you",
            veryCasual: "hey are you free for lunch tomorrow? let's do 12 if that works for you"
        )
        TestSupport.expectEqual(StyleRules.example(for: .formal, names: none), "Hey, are you free for lunch tomorrow? Let's do 12 if that works for you.")
        TestSupport.expectEqual(StyleRules.example(for: .casual, names: none), "Hey are you free for lunch tomorrow? Let's do 12 if that works for you")
        TestSupport.expectEqual(StyleRules.example(for: .veryCasual, names: none), "hey are you free for lunch tomorrow? let's do 12 if that works for you")
    }

    private static func oneWord() {
        check("Thanks.", casual: "Thanks", veryCasual: "thanks")
        check("Yes", casual: "Yes", veryCasual: "yes")
        check("Hey,", casual: "Hey", veryCasual: "hey")
    }

    private static func endings() {
        check("Are you coming?", casual: "Are you coming?", veryCasual: "are you coming?")
        check("That was great!", casual: "That was great!", veryCasual: "that was great!")
        check("Well, I guess...", casual: "Well I guess...", veryCasual: "well I guess...")
        check("So it goes…", casual: "So it goes…", veryCasual: "so it goes…")
        check("Done. Really done.", casual: "Done. Really done", veryCasual: "done. really done")
    }

    private static func abbreviations() {
        check("Bring chips, salsa, etc.", casual: "Bring chips, salsa, etc.", veryCasual: "bring chips, salsa, etc.")
        check("See you at 9 a.m.", casual: "See you at 9 a.m.", veryCasual: "see you at 9 a.m.")
        // The dot of an abbreviation is not a sentence end, so the next word keeps its capital.
        check("Fruit, e.g. Apples are fine.", casual: "Fruit, e.g. Apples are fine", veryCasual: "fruit, e.g. Apples are fine")
        check("Ask John F.", casual: "Ask John F.", veryCasual: "ask John F.")
        check("Made in the U.S.", casual: "Made in the U.S.", veryCasual: "made in the U.S.")
    }

    private static func pronounI() {
        check("I'm on my way. I think so.", casual: "I'm on my way. I think so", veryCasual: "I'm on my way. I think so")
        check("I’ll call. I've got it. I'd say yes.", casual: "I’ll call. I've got it. I'd say yes", veryCasual: "I’ll call. I've got it. I'd say yes")
        check("It works.", casual: "It works", veryCasual: "it works")
    }

    private static func acronyms() {
        check("NASA launched it. OK, fine.", casual: "NASA launched it. OK fine", veryCasual: "NASA launched it. OK fine")
        check("McDonald called. URLs break.", casual: "McDonald called. URLs break", veryCasual: "McDonald called. URLs break")
        check("Ok, fine.", casual: "Ok fine", veryCasual: "ok fine")
    }

    private static func dictionaryWords() {
        check("Jott is ready. Blue harbor is too.", casual: "Jott is ready. Blue harbor is too",
              veryCasual: "Jott is ready. Blue Harbor is too", dictionary: ["Jott", "Blue Harbor"])
        check("MacOS updated.", casual: "MacOS updated", veryCasual: "macOS updated", dictionary: ["macOS"])
        // Only whole words: "Jotting" is not the Dictionary word "Jott".
        check("Jotting it down.", casual: "Jotting it down", veryCasual: "jotting it down", dictionary: ["Jott"])
    }

    private static func names() {
        check("Sarah is here. Paris was fun.", casual: "Sarah is here. Paris was fun",
              veryCasual: "Sarah is here. Paris was fun", names: ["Sarah", "Paris"])
        check("Sarah is here.", casual: "Sarah is here", veryCasual: "sarah is here")
    }

    private static func numbers() {
        check("It costs 3.5 dollars.", casual: "It costs 3.5 dollars", veryCasual: "it costs 3.5 dollars")
        check("12 people came. Version 2.0 shipped.", casual: "12 people came. Version 2.0 shipped",
              veryCasual: "12 people came. version 2.0 shipped")
        check("The total is 42.", casual: "The total is 42", veryCasual: "the total is 42")
    }

    private static func quotesAndParentheses() {
        check("She said \"Hello.\" Then left.", casual: "She said \"Hello.\" Then left",
              veryCasual: "she said \"Hello.\" then left")
        check("\"Hey, you there?\" He asked.", casual: "\"Hey you there?\" He asked",
              veryCasual: "\"hey you there?\" he asked")
        check("(See the notes.) Then reply.", casual: "(See the notes.) Then reply", veryCasual: "(see the notes.) then reply")
        // Only a bare final "." is dropped.
        check("He said \"no.\"", casual: "He said \"no.\"", veryCasual: "he said \"no.\"")
    }

    private static func addresses() {
        check("Go to example.com. It is up.", casual: "Go to example.com. It is up", veryCasual: "go to example.com. it is up")
        check("Mail me at sam@example.com today.", casual: "Mail me at sam@example.com today",
              veryCasual: "mail me at sam@example.com today")
        check("Visit www.Example.org now.", casual: "Visit www.Example.org now", veryCasual: "visit www.Example.org now")
    }

    private static func paragraphs() {
        check("Hi, team.\n\nThe build is green.\nShip it.", casual: "Hi team.\n\nThe build is green.\nShip it",
              veryCasual: "hi team.\n\nthe build is green.\nship it")
    }

    private static func emptyAndWhitespace() {
        for style in DictationStyle.allCases {
            TestSupport.expectEqual(StyleRules.apply(style, to: "", names: none), "")
            TestSupport.expectEqual(StyleRules.apply(style, to: "  \n ", names: none), "  \n ")
        }
    }

    private static func emojiAndNonEnglish() {
        check("Great job 🎉.", casual: "Great job 🎉", veryCasual: "great job 🎉")
        check("🎉 Party time.", casual: "🎉 Party time", veryCasual: "🎉 Party time")
        check("Élodie arrive. Über cool.", casual: "Élodie arrive. Über cool",
              veryCasual: "Élodie arrive. über cool", names: ["Élodie"])
        check("Ça va. Ñandú visto.", casual: "Ça va. Ñandú visto", veryCasual: "ça va. ñandú visto")
    }

    private static func openers() {
        check("Yeah, sounds good. No, thanks.", casual: "Yeah sounds good. No thanks", veryCasual: "yeah sounds good. no thanks")
        // Not an opener, or not at a sentence start: the comma stays.
        check("Tomorrow, maybe. I said hey, you.", casual: "Tomorrow, maybe. I said hey, you", veryCasual: "tomorrow, maybe. I said hey, you")
        check("HAHA, nice.", casual: "HAHA nice", veryCasual: "HAHA nice")
        // An opener is never a name, even when the recogniser claims it ("Hi" as Hawaii).
        check("Hi, quick update. So, Sam is in.", casual: "Hi quick update. So Sam is in",
              veryCasual: "hi quick update. so Sam is in", names: ["Hi", "So", "Sam"])
        // With the real recogniser, on the sentence that exposed it.
        TestSupport.expectEqual(StyleRules.apply(.veryCasual, to: "Hi, quick update. The build is ready."),
                                "hi quick update. the build is ready")
    }

    private static func wordGuard() {
        TestSupport.expect(StyleRules.sameWords("Hey, you.", "hey you"), "Case and punctuation do not count")
        TestSupport.expect(!StyleRules.sameWords("Hey you", "Hey"), "A dropped word counts")
        TestSupport.expect(!StyleRules.sameWords("a b", "b a"), "Order counts")
        TestSupport.expectEqual(StyleRules.words("Let's do 12."), ["let", "s", "do", "12"])
    }

    /// The texting style's habits, one dimension at a time.
    private static func shapes() {
        func shaped(_ shape: StyleRules.Shape, _ text: String, dictionary: [String] = [], protected: [Range<Int>] = [],
                    file: StaticString = #filePath, line: UInt = #line) -> String {
            let result = StyleRules.styled(shape, to: text, dictionary: dictionary, protected: protected, names: none).text
            TestSupport.expect(StyleRules.sameWords(text, result), "Words changed: \(text) -> \(result)", file: file, line: line)
            return result
        }
        let noCommas = StyleRules.Shape(commas: .dropAll)
        // Every comma, wherever it is.
        TestSupport.expectEqual(shaped(noCommas, "Alright bro, sounds good \u{1F525}"), "Alright bro sounds good \u{1F525}")
        TestSupport.expectEqual(shaped(noCommas, "Off at 5:30, gotta drop the dog, so 6:30?"), "Off at 5:30 gotta drop the dog so 6:30?")
        // Lists read fine without them in a text ...
        TestSupport.expectEqual(shaped(noCommas, "Grab eggs, milk, bread and butter"), "Grab eggs milk bread and butter")
        // ... but not numbers, which would run together.
        TestSupport.expectEqual(shaped(noCommas, "It costs 1,000 and we need 6, 7 or 8 chairs"), "It costs 1,000 and we need 6, 7 or 8 chairs")
        TestSupport.expectEqual(shaped(noCommas, "ok,see you"), "ok see you")
        TestSupport.expectEqual(shaped(noCommas, "Wait,\nno"), "Wait\nno")
        // A Dictionary phrase and a replacement keep theirs.
        TestSupport.expectEqual(shaped(noCommas, "Lunch at Smith, Jones today, ok", dictionary: ["Smith, Jones"]),
                                "Lunch at Smith, Jones today ok")
        let text = "Meet at The Corner, Inc. later, ok"
        let start = Array(text).firstIndex(of: "T")!
        TestSupport.expectEqual(shaped(noCommas, text, protected: [start..<start + 16]), "Meet at The Corner, Inc. later ok")

        // A capital at every sentence start, but not where the word has its own case.
        let capital = StyleRules.Shape(starts: .capital)
        TestSupport.expectEqual(shaped(capital, "alright. see you then? sure"), "Alright. See you then? Sure")
        TestSupport.expectEqual(shaped(capital, "iPhone is fine. jot.app@example.com wrote"), "iPhone is fine. jot.app@example.com wrote")
        TestSupport.expectEqual(shaped(capital, "quellix is down", dictionary: ["quellix"]), "quellix is down")
        TestSupport.expectEqual(shaped(capital, "\u{1F525} nice"), "\u{1F525} nice")

        // A full stop for someone who always ends with one; never after ? ! or an emoji.
        let stop = StyleRules.Shape(finalStop: .add)
        TestSupport.expectEqual(shaped(stop, "See you at 6"), "See you at 6.")
        TestSupport.expectEqual(shaped(stop, "See you?"), "See you?")
        TestSupport.expectEqual(shaped(stop, "Nice \u{1F525}"), "Nice \u{1F525}")
        TestSupport.expectEqual(shaped(stop, "Done."), "Done.")

        // The three Styles are three shapes.
        for style in DictationStyle.allCases {
            let sample = "Hey, are you free for lunch? Let's do 12."
            TestSupport.expectEqual(StyleRules.styled(StyleRules.Shape(style), to: sample, names: none).text,
                                    StyleRules.apply(style, to: sample, names: none))
        }
    }

    private static func appKinds() {
        let cases: [(String?, AppKind)] = [
            ("com.apple.MobileSMS", .personal), ("com.hnc.Discord", .personal), ("COM.TDESKTOP.TELEGRAM", .personal),
            ("net.whatsapp.WhatsApp", .personal), ("org.whispersystems.signal-desktop", .personal),
            ("com.tinyspeck.slackmacgap", .work), ("com.microsoft.teams2", .work),
            ("com.apple.mail", .email), ("com.microsoft.Outlook", .email), ("com.mimestream.Mimestream", .email),
            ("com.anthropic.claudefordesktop", .aiAndCode), ("com.apple.Terminal", .aiAndCode),
            ("com.mitchellh.ghostty", .aiAndCode), ("com.todesktop.230313mzl4w4u92", .aiAndCode),
            ("com.apple.Safari", .other), ("com.google.Chrome", .other), ("com.apple.TextEdit", .other),
            ("com.apple.mail.extra", .other), ("com.apple", .other), (nil, .other), ("", .other),
        ]
        for (identifier, kind) in cases {
            TestSupport.expectEqual(AppKindTable.kind(forBundleIdentifier: identifier), kind)
        }
        TestSupport.expect(AppKindTable.isTerminal("COM.APPLE.TERMINAL"), "Terminal is a terminal")
        TestSupport.expect(!AppKindTable.isTerminal("com.anthropic.claudefordesktop"), "Claude is not a terminal")
        TestSupport.expect(!AppKindTable.isTerminal(nil), "nothing is not a terminal")
        var seen = Set<String>()
        for identifiers in AppKindTable.entries.values {
            for identifier in identifiers {
                TestSupport.expect(seen.insert(identifier.lowercased()).inserted, "Listed twice: \(identifier)")
            }
        }
    }

    private static func styleStorage() {
        let suite = "jot.tests.styles.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { fatalError("no defaults suite") }
        defer { defaults.removePersistentDomain(forName: suite) }
        for kind in AppKind.allCases {
            TestSupport.expectEqual(DictationStyleStore.load(from: defaults)[kind], .formal)
        }
        // "AI and code" takes "Everything else"'s style until it has its own.
        defaults.set("casual", forKey: DictationStyleStore.key(for: .other))
        TestSupport.expectEqual(DictationStyleStore.load(from: defaults)[.aiAndCode], .casual)
        defaults.set("formal", forKey: DictationStyleStore.key(for: .aiAndCode))
        TestSupport.expectEqual(DictationStyleStore.load(from: defaults)[.aiAndCode], .formal)
        defaults.removeObject(forKey: DictationStyleStore.key(for: .aiAndCode))
        defaults.removeObject(forKey: DictationStyleStore.key(for: .other))
        DictationStyleStore.save([.personal: .veryCasual, .work: .casual], to: defaults)
        let loaded = DictationStyleStore.load(from: defaults)
        TestSupport.expectEqual(loaded[.personal], .veryCasual)
        TestSupport.expectEqual(loaded[.work], .casual)
        TestSupport.expectEqual(loaded[.email], .formal)
        defaults.set("shouty", forKey: DictationStyleStore.key(for: .email))
        TestSupport.expectEqual(DictationStyleStore.load(from: defaults)[.email], .formal)
    }

    private static func timingsSummary() {
        var timings = DictationTimings(audioSeconds: 1.46, modelWaitMs: 0, audioDecodeMs: 1, whisperMs: 5.7, rulesMs: 0, pasteMs: 30)
        timings.style = "personal casual"
        TestSupport.expectEqual(
            timings.summary,
            "audio 1.46 s · model wait 0.0 ms · decode 1.0 ms · whisper 5.7 ms · rules 0.0 ms · style personal casual · paste 30 ms"
        )
        TestSupport.expectEqual(DictationTimings.audioSeconds(inSummary: timings.summary), 1.46)
    }
}
