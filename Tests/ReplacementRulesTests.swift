import Foundation

/// The Dictionary's replacements (Sources/Cleanup/Replacements.swift) and how
/// they pass through the style step. Synthetic text only.
enum ReplacementRulesTests {
    static func run() {
        wholeWordsIgnoringCase()
        phrasesAcrossPunctuationAndLineBreaks()
        longestFirst()
        noRescanOfInsertedText()
        possessiveAndTrailingPunctuation()
        writtenKeptExactly()
        protectedRanges()
        styleLeavesWrittenAlone()
        styleGuardStillWorks()
        validation()
        vocabularyHints()
        storage()
    }

    private static func r(_ heard: String, _ written: String) -> DictionaryReplacement {
        DictionaryReplacement(heard: heard, written: written)
    }

    private static func apply(_ list: [DictionaryReplacement], _ text: String) -> String {
        ReplacementRules.apply(list, to: text).text
    }

    private static func wholeWordsIgnoringCase() {
        let list = [r("blue harbor", "BlueHarbor-9"), r("jot", "Jott")]
        TestSupport.expectEqual(apply(list, "I tried Blue Harbor today."), "I tried BlueHarbor-9 today.")
        TestSupport.expectEqual(apply(list, "BLUE HARBOR is fine"), "BlueHarbor-9 is fine")
        // Only whole words: "jotting" and "Blueharbor" are left alone.
        TestSupport.expectEqual(apply(list, "I was jotting notes"), "I was jotting notes")
        TestSupport.expectEqual(apply(list, "Blueharbor is one word"), "Blueharbor is one word")
        TestSupport.expectEqual(apply(list, "jot it down"), "Jott it down")
        // Nothing to do: the text comes back as it was, no protected ranges.
        let untouched = ReplacementRules.apply(list, to: "Nothing here.")
        TestSupport.expectEqual(untouched.text, "Nothing here.")
        TestSupport.expectEqual(untouched.protected, [])
        TestSupport.expectEqual(ReplacementRules.apply([], to: "Blue Harbor").text, "Blue Harbor")
        TestSupport.expectEqual(apply(list, ""), "")
    }

    private static func phrasesAcrossPunctuationAndLineBreaks() {
        let list = [r("blue harbor", "BlueHarbor-9")]
        TestSupport.expectEqual(apply(list, "Blue, Harbor is good"), "BlueHarbor-9 is good")
        TestSupport.expectEqual(apply(list, "I use Blue\n Harbor daily"), "I use BlueHarbor-9 daily")
        TestSupport.expectEqual(apply(list, "Blue-Harbor"), "BlueHarbor-9")
        TestSupport.expectEqual(apply(list, "Blue. Harbor"), "BlueHarbor-9")
        // A word or a symbol in between is not the phrase.
        TestSupport.expectEqual(apply(list, "Blue and Harbor"), "Blue and Harbor")
        TestSupport.expectEqual(apply(list, "Blue & Harbor"), "Blue & Harbor")
    }

    private static func longestFirst() {
        let list = [r("harbor", "HARBOR"), r("blue harbor", "BlueHarbor-9"), r("blue harbor app", "the BlueHarbor-9 app")]
        TestSupport.expectEqual(apply(list, "the blue harbor app and blue harbor and harbor"),
                                "the the BlueHarbor-9 app and BlueHarbor-9 and HARBOR")
    }

    private static func noRescanOfInsertedText() {
        // "a" becomes "b c"; "b" must not then become "x", nor loop.
        let list = [r("a", "b c"), r("b", "x"), r("c", "a")]
        TestSupport.expectEqual(apply(list, "a b c"), "b c x a")
        // A written that contains its own heard is inserted once.
        TestSupport.expectEqual(apply([r("jot", "Jott jot")], "jot"), "Jott jot")
    }

    private static func possessiveAndTrailingPunctuation() {
        let list = [r("blue harbor", "BlueHarbor-9")]
        TestSupport.expectEqual(apply(list, "Blue Harbor's pill"), "BlueHarbor-9's pill")
        TestSupport.expectEqual(apply(list, "Blue Harbor\u{2019}s pill"), "BlueHarbor-9\u{2019}s pill")
        TestSupport.expectEqual(apply(list, "Have you tried Blue Harbor?"), "Have you tried BlueHarbor-9?")
        TestSupport.expectEqual(apply(list, "(Blue Harbor)."), "(BlueHarbor-9).")
    }

    private static func writtenKeptExactly() {
        let address = "12 Example Street\nSpringfield"
        TestSupport.expectEqual(apply([r("my address", address)], "Send it to my address please."),
                                "Send it to 12 Example Street\nSpringfield please.")
        TestSupport.expectEqual(apply([r("ana is", "anaïs")], "Ana is here"), "anaïs here")
    }

    private static func protectedRanges() {
        let out = ReplacementRules.apply([r("blue harbor", "BlueHarbor-9"), r("jot", "Jott")],
                                         to: "jot and Blue Harbor.")
        TestSupport.expectEqual(out.text, "Jott and BlueHarbor-9.")
        let chars = Array(out.text)
        TestSupport.expectEqual(out.protected.map { String(chars[$0]) }, ["Jott", "BlueHarbor-9"])
    }

    /// The style step may not touch a written: not its capitals, its final
    /// full stop, an opener comma inside it, or a sentence start inside it.
    private static func styleLeavesWrittenAlone() {
        func pipeline(_ style: DictationStyle, _ list: [DictionaryReplacement], _ text: String) -> String {
            let replaced = ReplacementRules.apply(list, to: text)
            return StyleRules.apply(style, to: replaced.text, protected: replaced.protected,
                                    names: SystemNameRecognizerStub())
        }
        let sign = r("sign off", "Thanks, Sam.")
        TestSupport.expectEqual(pipeline(.casual, [sign], "sign off"), "Thanks, Sam.")
        TestSupport.expectEqual(pipeline(.veryCasual, [sign], "sign off"), "Thanks, Sam.")
        // Outside the written the style still applies.
        TestSupport.expectEqual(pipeline(.veryCasual, [r("jot", "JOT app")], "Hey, I use jot. It is good."),
                                "hey I use JOT app. it is good")
        let block = r("reply", "Hi Dana.\nThanks.")
        TestSupport.expectEqual(pipeline(.veryCasual, [block], "Sure. reply"), "sure. Hi Dana.\nThanks.")
        // Without protection the same text would be restyled.
        TestSupport.expectEqual(StyleRules.apply(.veryCasual, to: "Thanks, Sam.", names: SystemNameRecognizerStub()),
                                "thanks Sam")
    }

    /// The guard compares the text going into the style step with the text
    /// coming out, so replacements (which change words) never trip it.
    private static func styleGuardStillWorks() {
        let replaced = ReplacementRules.apply([r("blue harbor", "BlueHarbor-9")], to: "Hey, blue harbor works.")
        let styled = StyleRules.apply(.casual, to: replaced.text, protected: replaced.protected,
                                      names: SystemNameRecognizerStub())
        TestSupport.expectEqual(styled, "Hey BlueHarbor-9 works")
        TestSupport.expect(StyleRules.sameWords(replaced.text, styled), "Style changed only punctuation and case")
    }

    private static func validation() {
        var list: [DictionaryReplacement] = []
        var result: ReplacementAddResult
        (list, result) = ReplacementRules.adding(heard: "  blue   harbor ", written: " BlueHarbor-9 ", to: list)
        guard case .added(let added) = result else { return TestSupport.expect(false, "Expected added") }
        TestSupport.expectEqual(added.heard, "blue harbor")
        TestSupport.expectEqual(added.written, "BlueHarbor-9")
        TestSupport.expectEqual(list.count, 1)

        TestSupport.expectEqual(ReplacementRules.adding(heard: "Blue Harbor", written: "x", to: list).result,
                                .duplicate("blue harbor"))
        TestSupport.expectEqual(ReplacementRules.adding(heard: "blue, harbor", written: "x", to: list).result,
                                .duplicate("blue harbor"))
        TestSupport.expectEqual(ReplacementRules.adding(heard: "", written: "x", to: list).result, .empty)
        TestSupport.expectEqual(ReplacementRules.adding(heard: "x", written: "  \n ", to: list).result, .empty)
        TestSupport.expectEqual(ReplacementRules.adding(heard: "!!", written: "x", to: list).result, .empty)

        let sixty = String(repeating: "a", count: 60)
        TestSupport.expect(ReplacementRules.adding(heard: sixty, written: "x", to: list).result != .heardTooLong,
                           "60 characters is allowed")
        TestSupport.expectEqual(ReplacementRules.adding(heard: sixty + "b", written: "x", to: list).result, .heardTooLong)
        let long = String(repeating: "w", count: 2000)
        TestSupport.expect(ReplacementRules.adding(heard: "long", written: long, to: list).result != .writtenTooLong,
                           "2,000 characters is allowed")
        TestSupport.expectEqual(ReplacementRules.adding(heard: "long", written: long + "w", to: list).result,
                                .writtenTooLong)
        // A refused add leaves the list as it was.
        TestSupport.expectEqual(ReplacementRules.adding(heard: "", written: "x", to: list).list, list)
    }

    private static func vocabularyHints() {
        // Replacements never reach Whisper's prompt: hinting the written text
        // changes what Jott hears, and the "when Jott hears X" rule stops matching.
        let list = [r("blue harbor", "BlueHarbor-9"), r("ana", "Anaïs")]
        TestSupport.expectEqual(ReplacementRules.promptVocabulary(dictionary: "Kubernetes,\nFigma", replacements: list),
                                "Kubernetes,\nFigma")
        TestSupport.expectEqual(ReplacementRules.promptVocabulary(dictionary: "", replacements: list), "")
    }

    private static func storage() {
        let defaults = UserDefaults(suiteName: "ReplacementRulesTests-\(UUID().uuidString)")!
        TestSupport.expectEqual(ReplacementStore.load(from: defaults), [])
        let list = [r("blue harbor", "BlueHarbor-9"), r("addr", "1 Main St\nSpringfield")]
        ReplacementStore.save(list, to: defaults)
        TestSupport.expectEqual(ReplacementStore.load(from: defaults), list)
        defaults.set(Data("not json".utf8), forKey: ReplacementStore.key)
        TestSupport.expectEqual(ReplacementStore.load(from: defaults), [])
    }
}

/// No names, so very casual lowercases deterministically.
private struct SystemNameRecognizerStub: NameRecognizing {
    func nameRanges(in text: String) -> [Range<String.Index>] { [] }
}
