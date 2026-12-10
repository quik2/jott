import Foundation
import SQLite3

/// "Your texting style": decoding Messages' attributedBody, which sent
/// messages count, the fingerprint and its sentence, what may be kept,
/// the example bank, retrieval, storage, the switches, and the whole learn
/// path against a synthetic chat.db with Messages' real schema. Every
/// message here is invented.
enum PersonalStyleTests {
    static func run() {
        decodesArchiverBodies()
        decodesTheRealWorldShape()
        refusesMalformedBodies()
        filtersSentMessages()
        fingerprintOfALowercaseTexter()
        fingerprintOfAPunctuatingTexter()
        fingerprintOfAnEmojiTexter()
        splitsLengthsAndCommas()
        coinagesExcludeNames()
        privacyStripping()
        exampleSelection()
        retrievalOrdering()
        retrievalByForm()
        hintsOnlyForMessaging()
        switchesApplyHabits()
        switchesLeaveProtectedTextAlone()
        styleKeepsTrackOfProtectedText()
        hintWithoutDictationSkipsExamples()
        pipelineHintOnlyForMessaging()
        pipelineSwitchesRunAfterStyle()
        pipelineSwitchesRunWithPolishOff()
        measuredHabitsWinOverTheStyle()
        switchThresholds()
        pipelineOtherAppsUnchanged()
        storageVersioningAndDeletion()
        databaseAccess()
        learnPathEndToEnd()
        accessSetupWalkThrough()
        accessSetupRestartAndStop()
        accessSetupResumesAtLaunch()
        accessPendingIsRemembered()
    }

    // MARK: - Helpers

    /// An `NSArchiver` (typedstream) archive made by the system itself. The
    /// class is reached at run time: it is deprecated, and only tests write it.
    static func archived(_ object: NSObject) -> Data {
        let archiver: AnyClass = NSClassFromString("NSArchiver")!
        let data = (archiver as AnyObject).perform(NSSelectorFromString("archivedDataWithRootObject:"), with: object)
        return data!.takeUnretainedValue() as! Data
    }

    /// What Messages stores: a mutable attributed string with its message-part attribute.
    static func messagesBody(_ text: String) -> Data {
        archived(NSMutableAttributedString(string: text, attributes: [
            NSAttributedString.Key("__kIMMessagePartAttributeName"): NSNumber(value: 0),
        ]))
    }

    static let lexicon = PersonalStyleLexicon(words: Set("""
        a about again all an and any are at back be been bring but can coffee come could day did do does done dinner \
        down eat food for free friday from fun get go going good got great had have he her here hey hi his home how \
        i if in is it just know late later let like little lunch make me meet more morning my need new night no not \
        now of oh ok okay on one out over park please pick really right same see send she should so some soon sorry \
        sounds sure take tell thanks that the then there they thing think this time to today tomorrow tonight too \
        up want was way we well were what when where who why will with work would yeah yes you your bike ride tea \
        movie walk dog cat call train station bus car door keys window plant plants kite hill otter octopus cactus \
        pot shop opens believe survived thriving honestly documentary cry tank escaped snacks bigger stuck tree \
        weekend game watch watching saw read book books cook cooking happy glad nice cool wait worry ready start \
        finish running run left leave leaving house store groceries milk bread eggs still almost seven
        """.split(whereSeparator: \.isWhitespace).map(String.init)), names: ["zephyrine", "marisol"])

    static func date(_ minutes: Double) -> Date { Date(timeIntervalSinceReferenceDate: 800_000_000 + minutes * 60) }

    /// Messages with a minute between each, in conversations 1...5 by turn.
    static func messages(_ texts: [String]) -> [SentMessage] {
        texts.enumerated().map { SentMessage(text: $0.element, date: date(Double($0.offset) * 3), conversation: Int64($0.offset % 5 + 1)) }
    }

    // MARK: - attributedBody

    private static func decodesArchiverBodies() {
        for text in ["hey are you up", "omw \u{1F62D}\u{1F480}", "caf\u{E9} at 9?", "line one\nline two",
                     String(repeating: "long message ", count: 20), "\u{1F469}\u{200D}\u{1F4BB} ok"] {
            TestSupport.expectEqual(AttributedBodyDecoder.text(from: messagesBody(text)), text)
            TestSupport.expectEqual(AttributedBodyDecoder.text(from: archived(NSAttributedString(string: text))), text)
        }
        // Over 127 bytes the length takes 0x81 and two bytes; over 65,535, 0x82 and four.
        let long = String(repeating: "x", count: 300)
        TestSupport.expect(messagesBody(long).contains(0x81), "a long text uses the two-byte length")
        TestSupport.expectEqual(AttributedBodyDecoder.text(from: messagesBody(long)), long)
        let huge = String(repeating: "y", count: 70_000)
        TestSupport.expectEqual(AttributedBodyDecoder.text(from: messagesBody(huge)), huge)
        TestSupport.expect(AttributedBodyDecoder.integer(in: [0x82, 0x10, 0x27, 0, 0], at: 0)! == (10_000, 5), "0x82 is a four-byte length")
        TestSupport.expect(AttributedBodyDecoder.integer(in: [0x81, 0x2C, 0x01], at: 0)! == (300, 3), "0x81 is a two-byte length")
        TestSupport.expect(AttributedBodyDecoder.integer(in: [0x85], at: 0) == nil, "a marker is not a length")
    }

    /// The bytes as Messages writes them: NSAttributedString over NSObject,
    /// the text as an NSString ("+" after 0x94), then the attribute run and
    /// its dictionary.
    static func realWorldBody(_ text: String) -> Data {
        let utf8 = Array(text.utf8)
        var bytes: [UInt8] = [0x04, 0x0B] + Array("streamtyped".utf8) + [0x81, 0xE8, 0x03, 0x84, 0x01, 0x40, 0x84, 0x84, 0x84, 0x12]
        bytes += Array("NSAttributedString".utf8) + [0x00, 0x84, 0x84, 0x08] + Array("NSObject".utf8) + [0x00, 0x85, 0x92]
        bytes += [0x84, 0x84, 0x84, 0x08] + Array("NSString".utf8) + [0x01, 0x94, 0x84, 0x01, 0x2B]
        bytes += utf8.count < 0x80 ? [UInt8(utf8.count)] : [0x81, UInt8(utf8.count & 0xFF), UInt8(utf8.count >> 8)]
        bytes += utf8
        bytes += [0x86, 0x84, 0x02, 0x69, 0x49, 0x01, UInt8(min(text.utf16.count, 127)), 0x92, 0x84, 0x84, 0x84, 0x0C]
        bytes += Array("NSDictionary".utf8) + [0x00, 0x94, 0x84, 0x01, 0x69, 0x01, 0x92, 0x84, 0x96, 0x96, 0x1D]
        bytes += Array("__kIMMessagePartAttributeName".utf8) + [0x86, 0x92, 0x84, 0x84, 0x84, 0x08]
        bytes += Array("NSNumber".utf8) + [0x00, 0x84, 0x84, 0x07] + Array("NSValue".utf8)
        bytes += [0x00, 0x94, 0x84, 0x01, 0x2A, 0x84, 0x99, 0x99, 0x00, 0x86, 0x86, 0x86]
        return Data(bytes)
    }

    private static func decodesTheRealWorldShape() {
        for text in ["see u tmrw", "lol \u{1F480}", String(repeating: "ab ", count: 60)] {
            TestSupport.expectEqual(AttributedBodyDecoder.text(from: realWorldBody(text)), text)
        }
    }

    private static func refusesMalformedBodies() {
        let good = [UInt8](realWorldBody("hello there"))
        // Where the text's length byte is: just after "+" (0x84 0x01 0x2B).
        let lengthAt = (0..<(good.count - 3)).first { good[$0] == 0x84 && good[$0 + 1] == 0x01 && good[$0 + 2] == 0x2B }! + 3
        TestSupport.expectEqual(good[lengthAt], 11)
        TestSupport.expect(AttributedBodyDecoder.text(from: Data()) == nil, "empty")
        TestSupport.expect(AttributedBodyDecoder.text(from: Data("not a stream at all".utf8)) == nil, "no signature")
        var wrongSignature = good
        wrongSignature[3] = 0x58
        TestSupport.expect(AttributedBodyDecoder.text(from: Data(wrongSignature)) == nil, "wrong signature")
        // Cut inside the text: the length runs past the end.
        TestSupport.expect(AttributedBodyDecoder.text(from: Data(good.prefix(lengthAt + 6))) == nil, "truncated")
        // A length that claims more than there is.
        var tooLong = good
        tooLong[lengthAt] = 0x7F
        TestSupport.expect(AttributedBodyDecoder.text(from: Data(tooLong.prefix(lengthAt + 40))) == nil, "length past the end")
        // A length that is a marker, not a number.
        var marker = good
        marker[lengthAt] = 0x86
        TestSupport.expect(AttributedBodyDecoder.text(from: Data(marker)) == nil, "marker for a length")
        // Invalid UTF-8 is not text.
        var invalid = good
        invalid[lengthAt + 1] = 0xFF
        TestSupport.expect(AttributedBodyDecoder.text(from: Data(invalid)) == nil, "invalid UTF-8")
        // No string class at all.
        let noString = Data([0x04, 0x0B] + Array("streamtyped".utf8) + [0x81, 0xE8, 0x03, 0x84, 0x01, 0x40, 0x86])
        TestSupport.expect(AttributedBodyDecoder.text(from: noString) == nil, "no string")
        // Random bytes after a valid header never crash and almost never decode.
        var generator = SplitMix(seed: 7)
        for _ in 0..<300 {
            var bytes = [UInt8](good.prefix(30))
            bytes += (0..<Int(generator.next() % 120)).map { _ in UInt8(generator.next() & 0xFF) }
            _ = AttributedBodyDecoder.text(from: Data(bytes))
        }
    }

    // MARK: - Filtering

    private static func filtersSentMessages() {
        typealias Row = SentMessageFilter.Row
        func skip(_ row: Row) -> SentMessageFilter.Skip? {
            if case .failure(let why) = SentMessageFilter.evaluate(row) { return why }
            return nil
        }
        TestSupport.expectEqual(try? SentMessageFilter.evaluate(Row(text: "  see you soon \n")).get(), "see you soon")
        TestSupport.expectEqual(skip(Row(text: "Loved \u{201C}see you soon\u{201D}", associatedType: 2000)), .reaction)
        TestSupport.expectEqual(skip(Row(text: "Laughed at \u{201C}the kite\u{201D}")), .reaction)
        TestSupport.expectEqual(skip(Row(text: "Emphasized an image")), .reaction)
        TestSupport.expectEqual(skip(Row(text: "ok", associatedType: 3001)), .reaction)
        TestSupport.expectEqual(skip(Row(text: "\u{FFFC}", hasAttachments: true)), .attachmentOnly)
        TestSupport.expectEqual(skip(Row(text: "\u{FFFC}\u{FFFC}")), .attachmentOnly)
        TestSupport.expectEqual(try? SentMessageFilter.evaluate(Row(text: "\u{FFFC}look at this", hasAttachments: true)).get(), "look at this")
        TestSupport.expectEqual(skip(Row(text: "   ")), .empty)
        TestSupport.expectEqual(skip(Row(text: nil)), .undecodable)
        TestSupport.expectEqual(skip(Row(text: "https://example.com/a?b=c")), .linkOnly)
        TestSupport.expectEqual(skip(Row(text: "example.org www.example.net/x")), .linkOnly)
        TestSupport.expectEqual(skip(Row(text: "https://example.com", balloonBundleID: "com.apple.messages.URLBalloonProvider")), .linkOnly)
        TestSupport.expectEqual(try? SentMessageFilter.evaluate(Row(text: "this one https://example.com")).get(), "this one https://example.com")
        TestSupport.expectEqual(skip(Row(text: String(repeating: "a", count: 501))), .tooLong)
        TestSupport.expectEqual(try? SentMessageFilter.evaluate(Row(text: String(repeating: "a", count: 500))).get(),
                                String(repeating: "a", count: 500))
        TestSupport.expectEqual(skip(Row(text: "poll", balloonBundleID: "com.apple.messages.MSMessageExtensionBalloonPlugin:0000")), .appMessage)
        TestSupport.expectEqual(skip(Row(text: "renamed", itemType: 2)), .appMessage)
        TestSupport.expectEqual(skip(Row(text: "voice", isAudio: true)), .appMessage)
        TestSupport.expectEqual(skip(Row(text: "oops", isRetracted: true)), .appMessage)
    }

    // MARK: - Fingerprint

    static let lowercaseTexts: [String] = {
        let base = [
            "omw rn", "lmk if u want food", "i think im gonna be late lol", "haha yesss", "tmrw works for me",
            "dont worry about it", "wait what", "ok see u soon \u{1F62D}", "i cant believe that lol", "rn im at the park",
            "u coming tonight", "lmk when ur home", "yeah tmrw is good", "lol same", "idk tbh", "send me the pics \u{1F480}",
            "im so tired rn", "didnt see that", "omw now", "i'll call u later",
        ]
        return (0..<10).flatMap { _ in base }
    }()

    private static func fingerprintOfALowercaseTexter() {
        let f = PersonalStyleFingerprinting.fingerprint(messages(lowercaseTexts), lexicon: lexicon)
        TestSupport.expectEqual(f.messageCount, 200)
        TestSupport.expectEqual(f.lowercaseStart, 1)
        TestSupport.expectEqual(f.endsWithFullStop, 0)
        TestSupport.expectEqual(f.fullStopOnStatements, 0)
        TestSupport.expect(f.lowercaseI > 0.95, "nearly every i is lower case: \(f.lowercaseI)")
        TestSupport.expect(f.apostropheFree > 0.85, "contractions without apostrophes: \(f.apostropheFree)")
        TestSupport.expectEqual(f.emojiMessages, 0.1)
        TestSupport.expectEqual(Set(f.topEmojis.map(\.value)), ["\u{1F62D}", "\u{1F480}"])
        let abbreviations = Dictionary(uniqueKeysWithValues: f.abbreviations.map { ($0.abbreviation, $0) })
        TestSupport.expectEqual(abbreviations["rn"]?.count, 30)
        TestSupport.expectEqual(abbreviations["rn"]?.rate, 1)
        TestSupport.expectEqual(abbreviations["lmk"]?.expansion, "let me know")
        TestSupport.expectEqual(abbreviations["tmrw"]?.count, 20)
        TestSupport.expectEqual(abbreviations["u"]?.rate, 1)
        TestSupport.expectEqual(abbreviations["lol"]?.expansion, nil)
        // The Writing page names the habits Jott applies, never the user's words.
        let description = PersonalStyleHints.summary(f)
        TestSupport.expectEqual(description, "Learned from your texts: lowercase first letter, no period at the end, hardly any commas, "
            + "lowercase \u{201C}i\u{201D}, no apostrophes. Used to match your formatting, and the voice of replies you ask Jott to write.")
        // Polish reads one register line: no abbreviation, no length.
        TestSupport.expectEqual(PersonalStyleHints.register(f), PersonalStyleHints.casualRegister)
        for word in ["rn", "lmk", "tmrw", "usually"] {
            TestSupport.expect(!PersonalStyleHints.register(f).contains(word) && !description.contains("\u{2018}\(word)"), word)
        }

        let profile = PersonalStyleProfile(learnedAt: date(0), analysedCount: 200, fingerprint: f, description: description,
                                           embedding: nil, examples: [])
        let hint = PersonalStyleHints.hint(for: .personal, dictation: "see you soon", profile: profile)!
        TestSupport.expectEqual(hint.register, PersonalStyleHints.casualRegister)
        TestSupport.expect(hint.lowercaseStart == true && hint.dropFinalPeriod == true && hint.lowercaseI == true
                           && hint.dropApostrophes == true && hint.dropCommas == true, "all habits settled on")
        TestSupport.expectEqual(Set(PersonalStyleHints.usualEmojis(f)), ["\u{1F62D}", "\u{1F480}"])
        TestSupport.expect(hint.abbreviations.contains { $0.abbreviation == "rn" }, "rn is a habit")
        TestSupport.expect(!hint.abbreviations.contains { $0.abbreviation == "lol" }, "lol has no phrase to replace")
    }

    private static func fingerprintOfAPunctuatingTexter() {
        let base = [
            "Sounds good. See you tomorrow.", "I'm running late, sorry!", "Can you send me the address?",
            "Thanks, that works for me.", "I don't think so.", "Let me know when you're home.", "Great, I'll call you later.",
            "Right now I'm at the station.", "We could meet at the park.", "That was a fun night.",
        ]
        let f = PersonalStyleFingerprinting.fingerprint(messages((0..<10).flatMap { _ in base }), lexicon: lexicon)
        TestSupport.expectEqual(f.lowercaseStart, 0)
        TestSupport.expectEqual(f.fullStopOnStatements, 1)
        TestSupport.expectEqual(f.lowercaseI, 0)
        TestSupport.expectEqual(f.apostropheFree, 0)
        TestSupport.expectEqual(f.emojiMessages, 0)
        TestSupport.expect(f.abbreviations.isEmpty, "no abbreviations")
        TestSupport.expectEqual(f.endsWithQuestion, 0.1)
        TestSupport.expectEqual(f.endsWithExclamation, 0.1)
        TestSupport.expectEqual(f.commaMessages, 0.3)
        let description = PersonalStyleHints.summary(f)
        TestSupport.expect(description.hasPrefix("Learned from your texts: capital first letter, a period at the end, apostrophes."), description)
        TestSupport.expect(!PersonalStyleHints.register(f).contains("Casual"), PersonalStyleHints.register(f))
        let profile = PersonalStyleProfile(learnedAt: date(0), analysedCount: 100, fingerprint: f, description: description,
                                           embedding: nil, examples: [])
        let hint = PersonalStyleHints.hint(for: .personal, dictation: "x", profile: profile)!
        // Settled the other way: always a capital, a full stop, "I" and the apostrophe.
        TestSupport.expect(hint.lowercaseStart == false && hint.dropFinalPeriod == false && hint.lowercaseI == false
                           && hint.dropApostrophes == false, "all habits settled off")
        // Commas in 30% of messages: neither always nor never, so the Style decides.
        TestSupport.expectEqual(hint.dropCommas, nil)
        TestSupport.expect(PersonalStyleHints.usualEmojis(f).isEmpty && hint.abbreviations.isEmpty, "no usual emoji, nothing abbreviated")
    }

    private static func fingerprintOfAnEmojiTexter() {
        let base = [
            "yes!! \u{1F60D}\u{1F60D}", "omg \u{1F62D}", "see you there \u{2728}", "\u{1F525}\u{1F525}\u{1F525}",
            "good morning \u{2600}\u{FE0F}", "lol \u{1F602}", "love it \u{1F60D}", "ok", "on my way \u{1F697}", "nice \u{1F44D}\u{1F3FD}",
        ]
        let f = PersonalStyleFingerprinting.fingerprint(messages((0..<10).flatMap { _ in base }), lexicon: lexicon)
        TestSupport.expectEqual(f.emojiMessages, 0.9)
        TestSupport.expectEqual(f.topEmojis.first?.value, "\u{1F525}")
        TestSupport.expectEqual(f.topEmojis.first?.count, 30)
        TestSupport.expectEqual(f.topEmojis[1].value, "\u{1F60D}")
        // A skin tone stays with its emoji.
        TestSupport.expect(f.topEmojis.contains { $0.value == "\u{1F44D}\u{1F3FD}" }, "skin tone kept")
        TestSupport.expectEqual(f.endsWithEmoji, 0.9)
        TestSupport.expect(f.topEmojis.count <= PersonalStyleFingerprinting.topEmojiCount, "at most twelve")
        TestSupport.expectEqual(PersonalStyleHints.usualEmojis(f).first, "\u{1F525}")
    }

    private static func splitsLengthsAndCommas() {
        let list = [
            SentMessage(text: "one", date: date(0), conversation: 1),
            SentMessage(text: "two words", date: date(0.5), conversation: 1),       // 30 s later: a split
            SentMessage(text: "three words here", date: date(0.9), conversation: 2), // other conversation
            SentMessage(text: "a, b, c, d", date: date(1.4), conversation: 1),      // 54 s after "two words": a split
            SentMessage(text: "five words in this one", date: date(10), conversation: 1),
        ]
        let f = PersonalStyleFingerprinting.fingerprint(list, lexicon: .empty)
        TestSupport.expectEqual(f.splitShare, 0.4)
        TestSupport.expectEqual(f.medianWords, 3)
        TestSupport.expectEqual(f.p25Words, 2)
        TestSupport.expectEqual(f.p75Words, 4)
        TestSupport.expectEqual(f.p90Words, 5)
        TestSupport.expectEqual(f.commasPerMessage, 0.6)
        TestSupport.expectEqual(f.commaMessages, 0.2)
        TestSupport.expectEqual(PersonalStyleFingerprinting.ending(of: "wait..."), .other)
        TestSupport.expectEqual(PersonalStyleFingerprinting.ending(of: "done."), .fullStop)
        TestSupport.expectEqual(PersonalStyleFingerprinting.ending(of: "ok \u{1F44D}"), .emoji)
        TestSupport.expectEqual(PersonalStyleFingerprinting.ending(of: "at 5"), .bare)
    }

    private static func coinagesExcludeNames() {
        var texts: [SentMessage] = []
        for i in 0..<60 {
            let conversation = Int64(i % 6)
            texts.append(SentMessage(text: "bruhh that was fun", date: date(Double(i) * 5), conversation: conversation))
            // A name the user capitalises.
            texts.append(SentMessage(text: "tell Quillon hi", date: date(Double(i) * 5 + 1), conversation: conversation))
            // A name in the word list's names.
            texts.append(SentMessage(text: "marisol is here", date: date(Double(i) * 5 + 2), conversation: conversation))
            // A word only ever used in one conversation (a pet's name, say).
            texts.append(SentMessage(text: "is snorbel ok", date: date(Double(i) * 5 + 3), conversation: 99))
        }
        // A name the user writes lower case, caught by the name check.
        texts += (0..<20).map { SentMessage(text: "dinner with brontis", date: date(Double(400 + $0)), conversation: Int64($0 % 4)) }
        let f = PersonalStyleFingerprinting.fingerprint(texts, lexicon: lexicon, looksLikeName: { $0 == "brontis" })
        TestSupport.expectEqual(f.frequentWords.map(\.value), ["bruhh"])
        TestSupport.expect(!PersonalStyleHints.summary(f).localizedCaseInsensitiveContains("quillon"), "no name in the sentence")
        // Without a word list, nothing is called a coinage.
        TestSupport.expect(PersonalStyleFingerprinting.fingerprint(texts, lexicon: .empty).frequentWords.isEmpty, "no list, no coinages")
        // Inflections of dictionary words are words.
        for word in ["walks", "watched", "cooking", "plants", "happier", "stopped"] {
            TestSupport.expect(PersonalStyleLexicon(words: ["walk", "watch", "cook", "plant", "happy", "stop"]).isWord(word), word)
        }
    }

    // MARK: - Privacy

    private static func privacyStripping() {
        for text in ["venmo me 20 for the tickets", "it was $40", "that's 30 bucks", "40 dollars lol", "only 5k left",
                     "\u{20AC}12 each", "your code is 482913", "the pin is 1234", "call me at +1 (555) 010-0199",
                     "my zip is 94110", "the wifi is Xk9#pq2z", "pw: a1b2c3d4"] {
            TestSupport.expect(PersonalStylePrivacy.strip(text) == nil, "never kept: \(text)")
            TestSupport.expect(!PersonalStylePrivacy.isSafeToKeep(text), "not an example: \(text)")
        }
        TestSupport.expectEqual(PersonalStylePrivacy.strip("check https://example.com/x now"), "check now")
        TestSupport.expectEqual(PersonalStylePrivacy.strip("look at example.org lol"), "look at lol")
        TestSupport.expectEqual(PersonalStylePrivacy.strip("send it to someone@example.com pls"), "send it to pls")
        TestSupport.expectEqual(PersonalStylePrivacy.strip("ask @kiteperson about it"), "ask about it")
        TestSupport.expectEqual(PersonalStylePrivacy.strip("im at 12 Elm Street now"), "im at now")
        TestSupport.expectEqual(PersonalStylePrivacy.strip("run `make check` first"), "run make check first")
        for text in ["check https://example.com/x now", "im at 12 Elm Street now", "if (a == b) { go() }",
                     "open ~/Documents/notes.txt", "apt 4b is upstairs"] {
            TestSupport.expect(!PersonalStylePrivacy.isSafeToKeep(text), "stripped, so not an example: \(text)")
        }
        for text in ["see you tomorrow", "see u at 10:30pm", "love u <3", "2 more mins", "lol \u{1F480}", "it's 3rd on the list"] {
            TestSupport.expect(PersonalStylePrivacy.isSafeToKeep(text), "kept: \(text)")
        }
    }

    // MARK: - Examples and retrieval

    private static func exampleSelection() {
        var texts: [String] = []
        for i in 0..<40 { texts.append(["see you at the park", "going for a walk now", "want to get lunch"][i % 3] + " \(i % 9)") }
        for i in 0..<30 { texts.append(["can you pick up milk?", "did you see that movie?", "are you home?"][i % 3]) }
        for i in 0..<30 { texts.append(["that was a really fun night with all of you and the dog", "i think we should leave for the station at about seven"][i % 2] + " \(i % 5)") }
        texts += ["venmo me 20", "my code is 123456", "tell zephyrine hi", "first line\nsecond line", "ok",
                  "check https://example.com", "see you at the park 1"]
        let list = messages(texts)
        let all = PersonalStyleExamples.select(from: list, lexicon: lexicon)
        for forbidden in ["venmo me 20", "my code is 123456", "tell zephyrine hi", "first line\nsecond line", "ok", "check https://example.com"] {
            TestSupport.expect(!all.contains(forbidden), "not kept: \(forbidden)")
        }
        TestSupport.expectEqual(Set(all).count, all.count)
        TestSupport.expectEqual(all.filter { $0 == "see you at the park 1" }.count, 1)
        // Newest first.
        TestSupport.expectEqual(all.first, "see you at the park 1")
        // Fewer places than messages: every kind still gets some.
        let few = PersonalStyleExamples.select(from: list, lexicon: lexicon, limit: 9)
        TestSupport.expect(few.count <= 9 && few.count >= 6, "about the limit: \(few.count)")
        TestSupport.expect(few.contains { $0.hasSuffix("?") }, "questions kept")
        TestSupport.expect(few.contains { $0.split(separator: " ").count > 10 }, "long messages kept")
        TestSupport.expect(few.contains { $0.split(separator: " ").count <= 7 && !$0.hasSuffix("?") }, "short messages kept")
        // The name check.
        let named = PersonalStyleExamples.select(from: list, lexicon: lexicon, containsName: { $0.contains("movie") })
        TestSupport.expect(!named.contains { $0.contains("movie") }, "a message with a name is dropped")
        // Without a word list, only the privacy and name checks apply.
        TestSupport.expect(PersonalStyleExamples.select(from: list, lexicon: .empty).contains("tell zephyrine hi"), "no list")
    }

    /// Vectors by topic, so the expected order is known.
    final class StubEmbedder: SentenceEmbedder, @unchecked Sendable {
        let identifier: String
        init(_ identifier: String = "stub-1") { self.identifier = identifier }
        func vector(for text: String) -> [Float]? {
            let t = text.lowercased()
            return [t.contains("park") || t.contains("outside") ? 1 : 0, t.contains("food") || t.contains("lunch") ? 1 : 0,
                    t.contains("movie") || t.contains("film") ? 1 : 0, 0.1]
        }
    }

    private static func retrievalOrdering() {
        let texts = ["the meeting moved to friday", "lunch at noon?", "see you at the park tmrw", "that movie was so good",
                     "see you at the park tmrw!", "lol same"]
        let embedder = StubEmbedder()
        let examples = texts.enumerated().map { PersonalStyleExample(id: "e\($0.offset)", text: $0.element, vector: embedder.vector(for: $0.element)) }

        // Lexical without an embedder.
        let lexical = PersonalStyleRetrieval.mostSimilar(to: "meet me at the park tomorrow", in: examples, count: 3,
                                                         embedder: nil, embedding: "stub-1")
        TestSupport.expectEqual(lexical.first?.text, "see you at the park tmrw")
        TestSupport.expect(!lexical.contains { $0.text == "see you at the park tmrw!" }, "a near-repeat is skipped")
        TestSupport.expectEqual(lexical.count, 3)

        // Semantic: "film" shares no word with "movie" but the vectors match.
        let semantic = PersonalStyleRetrieval.mostSimilar(to: "want to watch a film", in: examples, count: 3,
                                                          embedder: embedder, embedding: "stub-1")
        TestSupport.expectEqual(semantic.first?.text, "that movie was so good")
        // Another revision's vectors are not compared: lexical again.
        let mismatch = PersonalStyleRetrieval.mostSimilar(to: "want to watch a film", in: examples, count: 3,
                                                          embedder: StubEmbedder("stub-2"), embedding: "stub-1")
        TestSupport.expectEqual(mismatch.map(\.text), PersonalStyleRetrieval.mostSimilar(
            to: "want to watch a film", in: examples, count: 3, embedder: nil, embedding: nil).map(\.text))
        // Deterministic: ties keep the bank's order.
        let tie = PersonalStyleRetrieval.mostSimilar(to: "zzz", in: examples, count: 2, embedder: nil, embedding: nil)
        TestSupport.expectEqual(tie.map(\.id), ["e0", "e1"])
        TestSupport.expect(PersonalStyleRetrieval.mostSimilar(to: "x", in: [], count: 4, embedder: nil, embedding: nil).isEmpty, "empty bank")
        TestSupport.expectEqual(PersonalStyleRetrieval.mostSimilar(to: "x", in: Array(examples.prefix(2)), count: 4, embedder: nil, embedding: nil).count, 2)
        TestSupport.expectApproximatelyEqual(PersonalStyleRetrieval.cosine([1, 0], [1, 0]), 1)
        TestSupport.expectApproximatelyEqual(PersonalStyleRetrieval.cosine([1, 0], [0, 1]), 0)
    }

    /// Two by meaning, two by form: about as long, the same kind of message
    /// and, for someone who leaves commas out, a place where most people
    /// would put one and they did not.
    private static func retrievalByForm() {
        let texts = [
            "the park was packed today",            // meaning
            "we should go to the park sometime",    // meaning
            "Yeah I'm down but I gotta leave by 9", // form: a comma place, no comma
            "Ok sounds good see u there",           // form: a comma place, no comma
            "Yeah, sounds good",                    // a comma place, with the comma
            "lunch?",
            "what time works",
        ]
        let embedder = StubEmbedder()
        let examples = texts.enumerated().map {
            PersonalStyleExample(id: "e\($0.offset)", text: $0.element, vector: embedder.vector(for: $0.element))
        }
        let dictation = "yeah so I'll be at the park in ten minutes but I can't stay long"
        let picked = PersonalStyleRetrieval.forDictation(dictation, in: examples, count: 4, embedder: embedder,
                                                         embedding: "stub-1", dropsCommas: true)
        TestSupport.expectEqual(picked.map(\.text), ["the park was packed today", "we should go to the park sometime",
                                                     "Yeah I'm down but I gotta leave by 9", "Ok sounds good see u there"])
        // Deterministic.
        TestSupport.expectEqual(PersonalStyleRetrieval.forDictation(dictation, in: examples, count: 4, embedder: embedder,
                                                                    embedding: "stub-1", dropsCommas: true), picked)
        // Without the comma habit, form is length and kind of message only.
        let question = PersonalStyleRetrieval.forDictation("what time is lunch?", in: examples, count: 2, embedder: nil,
                                                           embedding: nil, dropsCommas: false)
        TestSupport.expectEqual(question.count, 2)
        TestSupport.expect(question.contains { $0.text == "lunch?" }, "a question for a question: \(question.map(\.text))")
        // The comma places.
        func place(_ text: String) -> Bool { PersonalStyleRetrieval.Form(text).commaPlace }
        TestSupport.expect(place("Yeah I'm down") && place("sounds good bro") && place("I'm in but only for an hour"), "comma places")
        TestSupport.expect(!place("see you soon") && !place("ok cool") && !place("but why"), "no comma place")
        // Fewer examples than asked: all of them, once.
        TestSupport.expectEqual(PersonalStyleRetrieval.forDictation("x", in: Array(examples.prefix(3)), count: 4, embedder: nil,
                                                                    embedding: nil, dropsCommas: true).count, 3)
        TestSupport.expect(PersonalStyleRetrieval.forDictation("x", in: [], count: 4, embedder: nil, embedding: nil,
                                                               dropsCommas: true).isEmpty, "empty bank")
    }

    private static func hintsOnlyForMessaging() {
        let f = PersonalStyleFingerprinting.fingerprint(messages(lowercaseTexts), lexicon: lexicon)
        let examples = (0..<8).map { PersonalStyleExample(id: "e\($0)", text: "example number \($0) at the park") }
        let profile = PersonalStyleProfile(learnedAt: date(0), analysedCount: 200, fingerprint: f, description: "d",
                                           embedding: nil, examples: examples)
        for kind in AppKind.allCases where kind != .personal {
            TestSupport.expect(PersonalStyleHints.hint(for: kind, dictation: "hi", profile: profile) == nil, "no hint for \(kind)")
        }
        TestSupport.expect(PersonalStyleHints.hint(for: .personal, dictation: "hi", profile: nil) == nil, "no profile, no hint")
        let hint = PersonalStyleHints.hint(for: .personal, dictation: "at the park", profile: profile)!
        TestSupport.expectEqual(hint.examples.count, PersonalStyleHints.exampleCount)
        TestSupport.expectEqual(hint.register, PersonalStyleHints.casualRegister)

        // The library answers from the store and follows replace().
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PersonalStyleStore(directory: folder.appendingPathComponent("Style"))
        try! store.save(profile)
        let library = PersonalStyleLibrary(store: store)
        TestSupport.expect(library.styleHint(for: .personal, dictation: "hi") != nil, "library hint")
        TestSupport.expect(library.styleHint(for: .email, dictation: "hi") == nil, "library: email")
        library.replace(with: nil)
        TestSupport.expect(library.styleHint(for: .personal, dictation: "hi") == nil, "forgotten")
    }

    private static func switchesApplyHabits() {
        func hint(_ abbreviations: [(String, String?, Int)], lowercaseI: Bool? = nil, dropApostrophes: Bool? = nil,
                  lowercaseStart: Bool = true) -> PersonalStyleHint {
            PersonalStyleHint(register: "", examples: [], lowercaseStart: lowercaseStart, dropFinalPeriod: true,
                              dropCommas: nil, lowercaseI: lowercaseI, dropApostrophes: dropApostrophes,
                              abbreviations: abbreviations.map { PersonalStyleAbbreviation(abbreviation: $0.0, count: $0.2, expansion: $0.1, rate: 0.9) })
        }
        let habits = hint([("rn", "right now", 30), ("idk", "i don't know", 9), ("u", "you", 40), ("ty", "thank you", 6),
                           ("tmr", "tomorrow", 3), ("tmrw", "tomorrow", 12)], lowercaseI: true, dropApostrophes: true)
        TestSupport.expectEqual(PersonalStyleSwitches.apply("I'm busy right now, I don't know when", hint: habits),
                                "im busy rn, idk when")
        TestSupport.expectEqual(PersonalStyleSwitches.apply("thank you, see you tomorrow", hint: habits), "ty, see u tmrw")
        TestSupport.expectEqual(PersonalStyleSwitches.apply("you're right, your call", hint: habits), "youre right, your call")
        TestSupport.expectEqual(PersonalStyleSwitches.apply("we'll see, it's fine, well ok", hint: habits), "we'll see, it's fine, well ok")
        TestSupport.expectEqual(PersonalStyleSwitches.apply("Right now? I dont know", hint: habits), "rn? idk")
        // A capital at a sentence start stays when the user starts with capitals.
        let capitals = hint([("rn", "right now", 30)], lowercaseStart: false)
        TestSupport.expectEqual(PersonalStyleSwitches.apply("Right now. Not right now.", hint: capitals), "Rn. Not rn.")
        TestSupport.expectEqual(PersonalStyleSwitches.lowercasePronoun("I think I'll go, Ian said I'd"), "i think i'll go, Ian said i'd")
        // Settled the other way: always "I" and always the apostrophe.
        let careful = hint([], lowercaseI: false, dropApostrophes: false, lowercaseStart: false)
        TestSupport.expectEqual(PersonalStyleSwitches.apply("i think im late, i'll call. dont wait, youre fine", hint: careful),
                                "I think I'm late, I'll call. don't wait, you're fine")
        TestSupport.expectEqual(PersonalStyleSwitches.apply("i.e. the pi is ok, so am i.", hint: careful), "i.e. the pi is ok, so am I.")
        TestSupport.expectEqual(PersonalStyleSwitches.apply("Dont, cant, theyre, wouldve, its, well, DONT", hint: careful),
                                "Don't, can't, they're, would've, its, well, DONT")
        // Unsettled switches change nothing.
        let none = hint([])
        TestSupport.expectEqual(PersonalStyleSwitches.apply("I don't know right now", hint: none), "I don't know right now")
    }

    // MARK: - In the pipeline

    /// No names anywhere: the tests decide what is a name.
    private struct NoNames: NameRecognizing {
        func nameRanges(in text: String) -> [Range<String.Index>] { [] }
    }

    static func habits(_ abbreviations: [(String, String)] = [], lowercaseStart: Bool? = nil, dropFinalPeriod: Bool? = nil,
                       dropCommas: Bool? = nil, lowercaseI: Bool? = nil, dropApostrophes: Bool? = nil) -> PersonalStyleHint {
        PersonalStyleHint(register: PersonalStyleHints.casualRegister, examples: ["omw"], lowercaseStart: lowercaseStart,
                          dropFinalPeriod: dropFinalPeriod, dropCommas: dropCommas, lowercaseI: lowercaseI,
                          dropApostrophes: dropApostrophes,
                          abbreviations: abbreviations.map { PersonalStyleAbbreviation(abbreviation: $0.0, count: 20, expansion: $0.1, rate: 0.9) })
    }

    /// A texter who does all of it.
    static let everything = habits([("rn", "right now"), ("idk", "i don't know")], lowercaseStart: true, dropFinalPeriod: true,
                                   lowercaseI: true, dropApostrophes: true)

    private static func switchesLeaveProtectedTextAlone() {
        // A replacement's text comes out exactly as written, wherever it is,
        // and the edits before it (shorter "rn") do not shift it off.
        let replaced = ReplacementRules.apply([DictionaryReplacement(heard: "my address", written: "1 Right Now Lane (I'm in Flat 2)")],
                                              to: "Right now I'm at my address. I don't know.")
        let out = StyleStep.apply(replaced, kind: .personal, chosen: .formal, hint: everything,
                                  dictionary: [], composed: true, names: NoNames())
        TestSupport.expectEqual(out.text, "rn im at 1 Right Now Lane (I'm in Flat 2). idk")
        // The Dictionary's words, any case, whole words only.
        TestSupport.expectEqual(PersonalStyleSwitches.apply("I'm reading don't panic right now", hint: everything,
                                                            dictionary: ["Don't Panic"]),
                                "im reading don't panic rn")
        // An apostrophe ends a word, as in Style, so "Don" covers "Don's"
        // and, erring on the side of leaving text alone, "don't".
        TestSupport.expectEqual(PersonalStyleSwitches.apply("I don't panic right now", hint: everything, dictionary: ["Don"]),
                                "i don't panic rn")
        TestSupport.expectEqual(PersonalStyleSwitches.apply("I can't panic right now", hint: everything, dictionary: ["Don"]),
                                "i cant panic rn")
        // Protected ranges are character offsets, also past an emoji.
        let text = "\u{1F600} I'm at I'm Home right now"
        let start = Array(text).firstIndex(of: "H")! - 4
        TestSupport.expectEqual(PersonalStyleSwitches.apply(text, hint: everything, protected: [start..<start + 8]),
                                "\u{1F600} im at I'm Home rn")
    }

    private static func styleKeepsTrackOfProtectedText() {
        let replaced = ReplacementRules.apply([DictionaryReplacement(heard: "the shop", written: "The Corner, Inc.")],
                                              to: "Hey, meet at the shop. Then lunch.")
        for style in DictationStyle.allCases {
            let styled = StyleRules.styled(style, to: replaced.text, protected: replaced.protected, names: NoNames())
            TestSupport.expectEqual(styled.text, StyleRules.apply(style, to: replaced.text, protected: replaced.protected,
                                                                  names: NoNames()))
            TestSupport.expectEqual(styled.protected.map { String(Array(styled.text)[$0]) }, ["The Corner, Inc."])
        }
        TestSupport.expectEqual(StyleRules.styled(.veryCasual, to: replaced.text, protected: replaced.protected,
                                                  names: NoNames()).text, "hey meet at The Corner, Inc.. then lunch")
    }

    private static func hintWithoutDictationSkipsExamples() {
        let f = PersonalStyleFingerprinting.fingerprint(messages(lowercaseTexts), lexicon: lexicon)
        let embedder = StubEmbedder()
        let examples = ["at the park", "lunch?"].enumerated().map {
            PersonalStyleExample(id: "e\($0.offset)", text: $0.element, vector: embedder.vector(for: $0.element))
        }
        let profile = PersonalStyleProfile(learnedAt: date(0), analysedCount: 200, fingerprint: f, description: "d",
                                           embedding: embedder.identifier, examples: examples)
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PersonalStyleStore(directory: folder.appendingPathComponent("Style"))
        try! store.save(profile)
        var made = 0
        let library = PersonalStyleLibrary(store: store, makeEmbedder: { made += 1; return embedder })
        // Polish off: the switches only, and the embedding is not loaded.
        let switches = library.styleHint(for: .personal, dictation: "")!
        TestSupport.expect(switches.examples.isEmpty, "no examples without a dictation")
        TestSupport.expect(switches.lowercaseStart == true, "the switches are there")
        TestSupport.expectEqual(made, 0)
        // Polish on: the examples most like the dictation.
        TestSupport.expectEqual(library.styleHint(for: .personal, dictation: "lunch at noon")!.examples.first, "lunch?")
        TestSupport.expectEqual(made, 1)
    }

    private static func pipelineHintOnlyForMessaging() {
        let text = ReplacementRules.Output(text: "I'm busy right now, I don't know.", protected: [])
        for kind in AppKind.allCases {
            let out = StyleStep.apply(text, kind: kind, chosen: .formal, hint: everything, dictionary: [],
                                      names: NoNames())
            if kind == .personal {
                // Words the user said are never swapped: "right now" stays.
                TestSupport.expectEqual(out.text, "im busy right now, i dont know")
                TestSupport.expectEqual(out.note, "personal formal + texting style")
                // A message Polish wrote for them uses their abbreviations.
                TestSupport.expectEqual(StyleStep.apply(text, kind: kind, chosen: .formal, hint: everything, dictionary: [],
                                                        composed: true, names: NoNames()).text, "im busy rn, idk")
            } else {
                // A hint handed over for another kind of app is ignored.
                TestSupport.expectEqual(out.text, text.text)
                TestSupport.expectEqual(out.note, "\(kind.rawValue) formal")
            }
        }
    }

    private static func pipelineSwitchesRunAfterStyle() {
        // Someone who drops apostrophes but writes a capital I. Very casual
        // keeps "I'm" at a sentence start; the switch then drops its
        // apostrophe. The other way round, Style would see "Im", which it
        // does not know, and lower-case it.
        let hint = habits(lowercaseStart: true, dropFinalPeriod: true, dropApostrophes: true)
        let text = ReplacementRules.Output(text: "I'm here. Don't wait.", protected: [])
        let out = StyleStep.apply(text, kind: .personal, chosen: .formal, hint: hint, dictionary: [], names: NoNames())
        TestSupport.expectEqual(out.text, "Im here. dont wait")
        let switchesFirst = StyleRules.apply(.veryCasual, to: PersonalStyleSwitches.apply(text.text, hint: hint), names: NoNames())
        TestSupport.expectEqual(switchesFirst, "im here. dont wait")
        // After Polish too: Polish's result goes through Style, then the switches.
        let polished = PolishStep.finish(input: "I'm here right now", reply: "I'm here right now.",
                                         protectedTexts: [], inputProtected: [])
        TestSupport.expectEqual(polished.outcome, .polished)
        let afterPolish = StyleStep.apply(ReplacementRules.Output(text: polished.text, protected: polished.protected),
                                          kind: .personal, chosen: .formal,
                                          hint: everything, dictionary: [], names: NoNames())
        TestSupport.expectEqual(afterPolish.text, "im here right now")
    }

    private static func pipelineSwitchesRunWithPolishOff() {
        // No profile (Polish off): the switches still apply. Each settled
        // habit replaces that one habit of the Style; the rest is the Style's.
        let hint = habits([("rn", "right now")], dropFinalPeriod: true, lowercaseI: true)
        let text = ReplacementRules.Output(text: "Hey, I'm busy right now.", protected: [])
        let out = StyleStep.apply(text, kind: .personal, chosen: .formal, hint: hint, dictionary: [], names: NoNames())
        TestSupport.expectEqual(out.text, "Hey, i'm busy right now")
        TestSupport.expectEqual(out.style, .formal)
        // Very casual fills what the texting style did not settle.
        let chosenVeryCasual = StyleStep.apply(text, kind: .personal, chosen: .veryCasual, hint: hint,
                                               dictionary: [], names: NoNames())
        TestSupport.expectEqual(chosenVeryCasual.style, .veryCasual)
        TestSupport.expectEqual(chosenVeryCasual.text, "hey i'm busy right now")
        // With nothing learned, Polish off: exactly the Style the user chose.
        let none = StyleStep.apply(text, kind: .personal, chosen: .formal, hint: nil, dictionary: [], names: NoNames())
        TestSupport.expectEqual(none.text, text.text)
        TestSupport.expectEqual(none.note, "personal formal")
    }

    /// The measured style wins over the Writing page's Style, one habit at a
    /// time; the Style decides only what the measurement leaves open.
    private static func measuredHabitsWinOverTheStyle() {
        let said = ReplacementRules.Output(text: "alright bro, sounds good \u{1F525}", protected: [])
        // The owner's real failure: capitals 97%, commas 0.6%, full stops 0.3%.
        let capitalNoCommas = habits(lowercaseStart: false, dropFinalPeriod: true, dropCommas: true, lowercaseI: false)
        for chosen in DictationStyle.allCases {
            let out = StyleStep.apply(said, kind: .personal, chosen: chosen, hint: capitalNoCommas, dictionary: [], names: NoNames())
            TestSupport.expectEqual(out.text, "Alright bro sounds good \u{1F525}")
        }
        // Each dimension on its own.
        func shape(_ chosen: DictationStyle, _ hint: PersonalStyleHint?) -> StyleRules.Shape { StyleStep.shape(chosen, hint: hint) }
        TestSupport.expectEqual(shape(.veryCasual, habits(lowercaseStart: false)).starts, .capital)
        TestSupport.expectEqual(shape(.formal, habits(lowercaseStart: true)).starts, .lower)
        TestSupport.expectEqual(shape(.veryCasual, habits()).starts, .lower)
        TestSupport.expectEqual(shape(.formal, habits()).starts, .asWritten)
        TestSupport.expectEqual(shape(.formal, habits(dropFinalPeriod: true)).finalStop, .drop)
        TestSupport.expectEqual(shape(.casual, habits(dropFinalPeriod: false)).finalStop, .add)
        TestSupport.expectEqual(shape(.casual, habits()).finalStop, .drop)
        TestSupport.expectEqual(shape(.formal, habits(dropCommas: true)).commas, .dropAll)
        TestSupport.expectEqual(shape(.casual, habits(dropCommas: false)).commas, .asWritten)
        TestSupport.expectEqual(shape(.casual, habits()).commas, .dropOpeners)
        TestSupport.expectEqual(shape(.casual, nil), StyleRules.Shape(.casual))
        // A capital where a sentence starts, and a full stop added for someone who always ends with one.
        let punctuator = habits(lowercaseStart: false, dropFinalPeriod: false, lowercaseI: false, dropApostrophes: false)
        let lower = ReplacementRules.Output(text: "ok i think so. dont worry, im on it", protected: [])
        TestSupport.expectEqual(StyleStep.apply(lower, kind: .personal, chosen: .veryCasual, hint: punctuator, dictionary: [],
                                                names: NoNames()).text,
                                "Ok I think so. Don't worry, I'm on it.")
        // The lower-case texter's switches win over a Formal choice.
        let texter = habits(lowercaseStart: true, dropFinalPeriod: true, dropCommas: true, lowercaseI: true, dropApostrophes: true)
        let formal = ReplacementRules.Output(text: "Yes, I'm free. Don't wait for me.", protected: [])
        TestSupport.expectEqual(StyleStep.apply(formal, kind: .personal, chosen: .formal, hint: texter, dictionary: [],
                                                names: NoNames()).text,
                                "yes im free. dont wait for me")
    }

    /// Thresholds: nearly always or nearly never, over enough chances.
    private static func switchThresholds() {
        var f = PersonalStyleFingerprinting.fingerprint(messages(lowercaseTexts), lexicon: lexicon)
        func switches() -> (Bool?, Bool?, Bool?, Bool?, Bool?) {
            let s = PersonalStyleHints.switches(f)
            return (s.lowercaseStart, s.dropFinalPeriod, s.dropCommas, s.lowercaseI, s.dropApostrophes)
        }
        // The owner's numbers.
        f.messageCount = 20_000
        f.lowercaseStart = 0.026; f.fullStopOnStatements = 0.003; f.endsWithFullStop = 0.003; f.endsBare = 0.92
        f.commaMessages = 0.006; f.medianWords = 4; f.lowercaseI = 0.06; f.pronounCount = 4822
        f.apostropheFree = 0.40; f.contractionCount = 3468
        var s = switches()
        TestSupport.expect(s.0 == false && s.1 == true && s.2 == true && s.3 == false && s.4 == nil, "the owner's switches: \(s)")
        // In between: left to the Style.
        f.lowercaseStart = 0.5; f.fullStopOnStatements = 0.5; f.commaMessages = 0.2; f.lowercaseI = 0.5
        s = switches()
        TestSupport.expect(s.0 == nil && s.1 == nil && s.2 == nil && s.3 == nil, "unsettled: \(s)")
        // The edges.
        f.lowercaseStart = 0.9; f.lowercaseI = 0.1; f.commaMessages = 0.039
        s = switches()
        TestSupport.expect(s.0 == true && s.3 == false && s.2 == true, "at the thresholds: \(s)")
        f.commaMessages = 0.04
        TestSupport.expectEqual(PersonalStyleHints.switches(f).dropCommas, nil)
        // Too few chances: nothing settled.
        f.commaMessages = 0; f.messageCount = 10; f.pronounCount = 5; f.contractionCount = 5
        f.apostropheFree = 1; f.endsWithFullStop = 0; f.endsBare = 1
        s = switches()
        TestSupport.expect(s.0 == nil && s.1 == nil && s.2 == nil && s.3 == nil && s.4 == nil, "too few: \(s)")
        // Short messages say nothing about commas.
        f = PersonalStyleFingerprinting.fingerprint(messages(lowercaseTexts), lexicon: lexicon)
        f.commaMessages = 0; f.medianWords = 2
        TestSupport.expectEqual(PersonalStyleHints.switches(f).dropCommas, nil)
    }

    private static func pipelineOtherAppsUnchanged() {
        // For every other kind of app, any Style and a replacement in the
        // text, the result is byte for byte what Jott typed before the
        // texting style: Style alone.
        let replacements = [DictionaryReplacement(heard: "my address", written: "1 Right Now Lane, I'm in Flat 2.")]
        let dictionary = ["Don't Panic"]
        let texts = ["Hey, I'm at my address right now.", "Don't Panic is good. I don't know!", "ok, thank you, see you"]
        for kind in AppKind.allCases where kind != .personal {
            for chosen in DictationStyle.allCases {
                for text in texts {
                    let replaced = ReplacementRules.apply(replacements, to: text)
                    let before = StyleRules.apply(chosen, to: replaced.text, dictionary: dictionary,
                                                  protected: replaced.protected, names: NoNames())
                    let now = StyleStep.apply(replaced, kind: kind, chosen: chosen, hint: everything,
                                              dictionary: dictionary, names: NoNames())
                    TestSupport.expectEqual(Array(now.text.utf8), Array(before.utf8))
                    TestSupport.expectEqual(now.note, "\(kind.rawValue) \(chosen.rawValue)")
                }
            }
        }
    }

    // MARK: - Storage

    static func temporaryFolder() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("jot-style-tests-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func storageVersioningAndDeletion() {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PersonalStyleStore(directory: folder.appendingPathComponent("Style"))
        TestSupport.expect(store.load() == nil, "nothing saved yet")
        let f = PersonalStyleFingerprinting.fingerprint(messages(lowercaseTexts), lexicon: lexicon)
        let profile = PersonalStyleProfile(
            learnedAt: Date(timeIntervalSince1970: 1_796_342_400), analysedCount: 200, fingerprint: f,
            description: PersonalStyleHints.summary(f), embedding: "stub-1",
            examples: [PersonalStyleExample(id: "e0", text: "omw rn \u{1F62D}", vector: [0.25, -1.5, 3.0e-7, .greatestFiniteMagnitude]),
                       PersonalStyleExample(id: "e1", text: "lol same")])
        try! store.save(profile)
        TestSupport.expectEqual(store.load(), profile)
        let attributes = { (path: String) in try! FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as! Int }
        TestSupport.expectEqual(attributes(store.directory.path), 0o700)
        TestSupport.expectEqual(attributes(store.fileURL.path), 0o600)
        // Only what the profile holds: no other file, and the format says its version.
        TestSupport.expectEqual(try! FileManager.default.contentsOfDirectory(atPath: store.directory.path), ["style.json"])
        let json = try! JSONSerialization.jsonObject(with: Data(contentsOf: store.fileURL)) as! [String: Any]
        TestSupport.expectEqual(json["version"] as? Int, 1)
        // Another version reads as no style; so does garbage.
        let newer = try! String(contentsOf: store.fileURL, encoding: .utf8).replacingOccurrences(of: "\"version\":1", with: "\"version\":2")
        try! newer.write(to: store.fileURL, atomically: true, encoding: .utf8)
        TestSupport.expect(store.load() == nil, "another version")
        try! Data("{".utf8).write(to: store.fileURL)
        TestSupport.expect(store.load() == nil, "garbage")
        // A folder that was too open is tightened.
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: store.directory.path)
        try! store.save(profile)
        TestSupport.expectEqual(attributes(store.directory.path), 0o700)
        // Forget deletes the folder; forgetting again is fine.
        try! store.forget()
        TestSupport.expect(!FileManager.default.fileExists(atPath: store.directory.path), "folder deleted")
        try! store.forget()
        TestSupport.expect(store.load() == nil, "nothing after forgetting")
        TestSupport.expect(PersonalStyleStore.defaultDirectory.path.hasSuffix("Application Support/\(AppName.displayName)/Style"),
                           PersonalStyleStore.defaultDirectory.path)
    }

    // MARK: - The database

    /// Messages' tables as macOS 26 creates them (the column lists are the
    /// system's own, from IMDPersistence), so the reader meets the real thing.
    static let schema = """
        CREATE TABLE handle (ROWID INTEGER PRIMARY KEY AUTOINCREMENT UNIQUE, id TEXT NOT NULL, country TEXT, service TEXT NOT NULL, uncanonicalized_id TEXT, person_centric_id TEXT, UNIQUE (id, service));
        CREATE TABLE chat (ROWID INTEGER PRIMARY KEY AUTOINCREMENT, guid TEXT UNIQUE NOT NULL, style INTEGER, state INTEGER, account_id TEXT, properties BLOB, chat_identifier TEXT, service_name TEXT, room_name TEXT, account_login TEXT, is_archived INTEGER DEFAULT 0, last_addressed_handle TEXT, display_name TEXT, group_id TEXT, is_filtered INTEGER DEFAULT 0, successful_query INTEGER, engram_id TEXT, server_change_token TEXT, ck_sync_state INTEGER DEFAULT 0, original_group_id TEXT, last_read_message_timestamp INTEGER DEFAULT 0, cloudkit_record_id TEXT, last_addressed_sim_id TEXT, is_blackholed INTEGER DEFAULT 0, syndication_date INTEGER DEFAULT 0, syndication_type INTEGER DEFAULT 0, is_recovered INTEGER DEFAULT 0, is_deleting_incoming_messages INTEGER DEFAULT 0, is_pending_review INTEGER DEFAULT 0);
        CREATE TABLE chat_message_join (chat_id INTEGER REFERENCES chat (ROWID) ON DELETE CASCADE, message_id INTEGER REFERENCES message (ROWID) ON DELETE CASCADE, message_date INTEGER DEFAULT 0, PRIMARY KEY (chat_id, message_id));
        CREATE TABLE chat_handle_join (chat_id INTEGER REFERENCES chat (ROWID) ON DELETE CASCADE, handle_id INTEGER REFERENCES handle (ROWID) ON DELETE CASCADE, UNIQUE(chat_id, handle_id));
        CREATE TABLE message (ROWID INTEGER PRIMARY KEY AUTOINCREMENT, guid TEXT UNIQUE NOT NULL, text TEXT, replace INTEGER DEFAULT 0, service_center TEXT, handle_id INTEGER DEFAULT 0, subject TEXT, country TEXT, attributedBody BLOB, version INTEGER DEFAULT 0, type INTEGER DEFAULT 0, service TEXT, account TEXT, account_guid TEXT, error INTEGER DEFAULT 0, date INTEGER, date_read INTEGER, date_delivered INTEGER, is_delivered INTEGER DEFAULT 0, is_finished INTEGER DEFAULT 0, is_emote INTEGER DEFAULT 0, is_from_me INTEGER DEFAULT 0, is_empty INTEGER DEFAULT 0, is_delayed INTEGER DEFAULT 0, is_auto_reply INTEGER DEFAULT 0, is_prepared INTEGER DEFAULT 0, is_read INTEGER DEFAULT 0, is_system_message INTEGER DEFAULT 0, is_sent INTEGER DEFAULT 0, has_dd_results INTEGER DEFAULT 0, is_service_message INTEGER DEFAULT 0, is_forward INTEGER DEFAULT 0, was_downgraded INTEGER DEFAULT 0, is_archive INTEGER DEFAULT 0, cache_has_attachments INTEGER DEFAULT 0, cache_roomnames TEXT, was_data_detected INTEGER DEFAULT 0, was_deduplicated INTEGER DEFAULT 0, is_audio_message INTEGER DEFAULT 0, is_played INTEGER DEFAULT 0, date_played INTEGER, item_type INTEGER DEFAULT 0, other_handle INTEGER DEFAULT -1, group_title TEXT, group_action_type INTEGER DEFAULT 0, share_status INTEGER, share_direction INTEGER, is_expirable INTEGER DEFAULT 0, expire_state INTEGER DEFAULT 0, message_action_type INTEGER DEFAULT 0, message_source INTEGER DEFAULT 0, associated_message_guid TEXT, associated_message_type INTEGER DEFAULT 0, balloon_bundle_id TEXT, payload_data BLOB, expressive_send_style_id TEXT, associated_message_range_location INTEGER DEFAULT 0, associated_message_range_length INTEGER DEFAULT 0, time_expressive_send_played INTEGER, message_summary_info BLOB, ck_sync_state INTEGER DEFAULT 0, ck_record_id TEXT, ck_record_change_tag TEXT, destination_caller_id TEXT, is_corrupt INTEGER DEFAULT 0, reply_to_guid TEXT, sort_id INTEGER, is_spam INTEGER DEFAULT 0, has_unseen_mention INTEGER DEFAULT 0, thread_originator_guid TEXT, thread_originator_part TEXT, syndication_ranges TEXT, synced_syndication_ranges TEXT, was_delivered_quietly INTEGER DEFAULT 0, did_notify_recipient INTEGER DEFAULT 0, date_retracted INTEGER, date_edited INTEGER, date_recovered INTEGER, was_detonated INTEGER DEFAULT 0, part_count INTEGER, is_stewie INTEGER DEFAULT 0, is_sos INTEGER DEFAULT 0, is_critical INTEGER DEFAULT 0, bia_reference_id TEXT DEFAULT NULL, is_kt_verified INTEGER DEFAULT 0, fallback_hash TEXT DEFAULT NULL, associated_message_emoji TEXT DEFAULT NULL, is_pending_satellite_send INTEGER DEFAULT 0, needs_relay INTEGER DEFAULT 0, schedule_type INTEGER DEFAULT 0, schedule_state INTEGER DEFAULT 0, sent_or_received_off_grid INTEGER DEFAULT 0, is_time_sensitive INTEGER DEFAULT 0, ck_chat_id TEXT DEFAULT NULL);
        CREATE INDEX message_idx_date ON message(date);
        """

    /// A writable connection to a synthetic chat.db (WAL, as Messages keeps it).
    final class Fixture {
        let url: URL
        let db: OpaquePointer
        private var nextGuid = 0

        init(at url: URL) {
            self.url = url
            var handle: OpaquePointer?
            precondition(sqlite3_open(url.path, &handle) == SQLITE_OK)
            db = handle!
            exec("PRAGMA journal_mode = WAL")
            // Keep everything in the WAL, as a running Messages does.
            exec("PRAGMA wal_autocheckpoint = 0")
            exec(PersonalStyleTests.schema)
            exec("INSERT INTO handle (id, service) VALUES ('+15550100001', 'iMessage'), ('friend@example.com', 'iMessage')")
            exec("INSERT INTO chat (guid, chat_identifier, service_name) VALUES ('iMessage;-;one', 'one', 'iMessage'), ('iMessage;-;two', 'two', 'iMessage'), ('iMessage;+;group', 'group', 'iMessage')")
        }

        func exec(_ sql: String) {
            var error: UnsafeMutablePointer<CChar>?
            if sqlite3_exec(db, sql, nil, nil, &error) != SQLITE_OK {
                fatalError("fixture SQL failed: \(error.map { String(cString: $0) } ?? "?")")
            }
        }

        /// Inserts one message (minutes after a fixed moment, stored in
        /// nanoseconds as Messages does) and joins it to a chat.
        func insert(text: String?, body: Data? = nil, fromMe: Bool = true, minutes: Double, chat: Int64 = 1,
                    associatedType: Int = 0, attachments: Bool = false, itemType: Int = 0, balloon: String? = nil,
                    audio: Bool = false, retracted: Bool = false) {
            nextGuid += 1
            var statement: OpaquePointer?
            let sql = """
                INSERT INTO message (guid, text, attributedBody, handle_id, service, date, is_from_me, is_finished, is_sent,
                    associated_message_type, cache_has_attachments, item_type, balloon_bundle_id, is_audio_message, date_retracted)
                VALUES (?, ?, ?, 1, 'iMessage', ?, ?, 1, ?, ?, ?, ?, ?, ?, ?)
                """
            precondition(sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK)
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(statement, 1, "guid-\(nextGuid)", -1, transient)
            if let text { sqlite3_bind_text(statement, 2, text, -1, transient) } else { sqlite3_bind_null(statement, 2) }
            if let body {
                _ = body.withUnsafeBytes { sqlite3_bind_blob(statement, 3, $0.baseAddress, Int32(body.count), transient) }
            } else {
                sqlite3_bind_null(statement, 3)
            }
            sqlite3_bind_int64(statement, 4, Int64((800_000_000 + minutes * 60) * 1_000_000_000))
            sqlite3_bind_int(statement, 5, fromMe ? 1 : 0)
            sqlite3_bind_int(statement, 6, fromMe ? 1 : 0)
            sqlite3_bind_int(statement, 7, Int32(associatedType))
            sqlite3_bind_int(statement, 8, attachments ? 1 : 0)
            sqlite3_bind_int(statement, 9, Int32(itemType))
            if let balloon { sqlite3_bind_text(statement, 10, balloon, -1, transient) } else { sqlite3_bind_null(statement, 10) }
            sqlite3_bind_int(statement, 11, audio ? 1 : 0)
            sqlite3_bind_int64(statement, 12, retracted ? 1 : 0)
            precondition(sqlite3_step(statement) == SQLITE_DONE)
            sqlite3_finalize(statement)
            exec("INSERT INTO chat_message_join (chat_id, message_id, message_date) VALUES (\(chat), last_insert_rowid(), 0)")
        }

        func close() { sqlite3_close(db) }
    }

    private static func databaseAccess() {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        TestSupport.expectEqual(MessagesDatabase.access(folder.appendingPathComponent("chat.db")), .missing)
        let locked = folder.appendingPathComponent("locked.db")
        FileManager.default.createFile(atPath: locked.path, contents: Data())
        try! FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        TestSupport.expectEqual(MessagesDatabase.access(locked), .noPermission)
        try! FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: locked.path)
        TestSupport.expectEqual(MessagesDatabase.access(locked), .readable)
        // A database without Messages' tables.
        var other: OpaquePointer?
        let otherURL = folder.appendingPathComponent("other.db")
        sqlite3_open(otherURL.path, &other)
        sqlite3_exec(other, "CREATE TABLE notes (body TEXT)", nil, nil, nil)
        sqlite3_close(other)
        do {
            _ = try MessagesDatabase.readSentMessages(at: otherURL)
            TestSupport.expect(false, "not a Messages database")
        } catch {
            TestSupport.expectEqual(error as? MessagesDatabase.ReadError, .notMessages)
        }
        TestSupport.expectEqual(MessagesDatabase.date(0), Date(timeIntervalSinceReferenceDate: 0))
        TestSupport.expectEqual(MessagesDatabase.date(600_000_000), Date(timeIntervalSinceReferenceDate: 600_000_000))
        TestSupport.expectEqual(MessagesDatabase.date(600_000_000_000_000_000), Date(timeIntervalSinceReferenceDate: 600_000_000))
        TestSupport.expect(MessagesDatabase.liveURI(URL(fileURLWithPath: "/tmp/a b/chat.db")) == "file:/tmp/a%20b/chat.db?mode=ro",
                           MessagesDatabase.liveURI(URL(fileURLWithPath: "/tmp/a b/chat.db")))
    }

    /// The whole path: a synthetic chat.db in WAL mode, still open for
    /// writing (as Messages keeps it), read, filtered, learned, saved,
    /// loaded and asked for a hint.
    private static func learnPathEndToEnd() {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = Fixture(at: folder.appendingPathComponent("chat.db"))
        defer { fixture.close() }

        var minute = 0.0
        var sentKept: [String] = []
        for (index, text) in lowercaseTexts.prefix(80).enumerated() {
            minute += 3
            // Half with text, half (as current macOS writes them) with only an attributedBody.
            if index % 2 == 0 {
                fixture.insert(text: text, minutes: minute, chat: Int64(index % 3 + 1))
            } else {
                fixture.insert(text: nil, body: messagesBody(text), minutes: minute, chat: Int64(index % 3 + 1))
            }
            sentKept.append(text)
            // What others wrote is never read.
            fixture.insert(text: "RECEIVED \(index) do not read", body: messagesBody("RECEIVED body"), fromMe: false,
                           minutes: minute + 1, chat: Int64(index % 3 + 1))
        }
        // Rows that are skipped.
        fixture.insert(text: "Loved \u{201C}omw rn\u{201D}", minutes: minute + 2, associatedType: 2000)
        fixture.insert(text: "\u{FFFC}", minutes: minute + 3, attachments: true)
        fixture.insert(text: "https://example.com/photo", minutes: minute + 4)
        fixture.insert(text: String(repeating: "long ", count: 120), minutes: minute + 5)
        fixture.insert(text: nil, body: Data([1, 2, 3]), minutes: minute + 6)
        fixture.insert(text: "named the group", minutes: minute + 7, itemType: 2)
        fixture.insert(text: "game", minutes: minute + 8, balloon: "com.apple.messages.MSMessageExtensionBalloonPlugin:x")
        fixture.insert(text: "unsent", minutes: minute + 9, retracted: true)
        // The newest sent message, only in the WAL: a live reader must see it.
        fixture.insert(text: nil, body: realWorldBody("newest one rn"), minutes: minute + 10, chat: 2)
        sentKept.append("newest one rn")

        let result = try! MessagesDatabase.readSentMessages(at: fixture.url)
        TestSupport.expectEqual(result.messages.count, 81)
        TestSupport.expectEqual(result.messages.first?.text, "newest one rn")
        TestSupport.expectEqual(result.messages.first?.conversation, 2)
        TestSupport.expectEqual(Set(result.messages.map(\.text)), Set(sentKept))
        TestSupport.expect(!result.messages.contains { $0.text.contains("RECEIVED") }, "no received message is read")
        TestSupport.expectEqual(result.rowsRead, 89)
        TestSupport.expectEqual(result.skipped[.reaction], 1)
        TestSupport.expectEqual(result.skipped[.attachmentOnly], 1)
        TestSupport.expectEqual(result.skipped[.linkOnly], 1)
        TestSupport.expectEqual(result.skipped[.tooLong], 1)
        TestSupport.expectEqual(result.skipped[.undecodable], 1)
        TestSupport.expectEqual(result.skipped[.appMessage], 3)
        TestSupport.expect(zip(result.messages, result.messages.dropFirst()).allSatisfy { $0.date >= $1.date }, "newest first")
        // The limit keeps the most recent.
        let limited = try! MessagesDatabase.readSentMessages(at: fixture.url, limit: 5)
        TestSupport.expectEqual(limited.messages.map(\.text), Array(result.messages.prefix(5).map(\.text)))
        // The reader wrote nothing: the database and its WAL are as the writer left them.
        let walSize = (try? FileManager.default.attributesOfItem(atPath: fixture.url.path + "-wal")[.size] as? Int) ?? 0
        TestSupport.expect(walSize > 0, "the WAL is still there")

        // Learn, save, load, hint.
        switch PersonalStyleLearner.learn(from: Array(result.messages.prefix(30)), lexicon: lexicon, embedder: nil, now: date(0)) {
        case .failure(.tooFewMessages(let count)): TestSupport.expectEqual(count, 30)
        case .success: TestSupport.expect(false, "30 messages are too few")
        }
        let embedder = StubEmbedder()
        guard case .success(let profile) = PersonalStyleLearner.learn(from: result.messages, lexicon: lexicon,
                                                                      embedder: embedder, now: date(0)) else {
            return TestSupport.expect(false, "learned")
        }
        TestSupport.expectEqual(profile.analysedCount, 81)
        TestSupport.expectEqual(profile.embedding, "stub-1")
        TestSupport.expect(!profile.examples.isEmpty && profile.examples.count <= PersonalStyleExamples.maxKept, "examples kept")
        TestSupport.expect(profile.examples.allSatisfy { $0.vector?.count == 4 }, "vectors stored")
        TestSupport.expect(profile.examples.allSatisfy { sentKept.contains($0.text) }, "examples are the user's own messages, whole")
        TestSupport.expect(profile.description.hasPrefix("Learned from your texts: lowercase first letter"), profile.description)
        let store = PersonalStyleStore(directory: folder.appendingPathComponent("Style"))
        try! store.save(profile)
        let library = PersonalStyleLibrary(store: PersonalStyleStore(directory: store.directory), makeEmbedder: { embedder })
        let hint = library.styleHint(for: .personal, dictation: "heading to the park now")!
        TestSupport.expect((3...5).contains(hint.examples.count) || hint.examples.count == profile.examples.count, "3 to 5 examples")
        TestSupport.expect(hint.lowercaseStart == true && hint.dropFinalPeriod == true, "switches from the fingerprint")
        TestSupport.expectEqual(PersonalStyleSwitches.apply("I'm on my way, see you right now", hint: hint), "im omw, see u rn")
    }

    // MARK: - Full Disk Access walk-through

    /// Allow access → waiting → learn the moment the database opens; never
    /// learns unless the user started it.
    private static func accessSetupWalkThrough() {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var setup = PersonalStyleAccessSetup()
        TestSupport.expectEqual(setup.phase, .idle)
        // Idle: access appearing on its own starts nothing.
        TestSupport.expectEqual(setup.check(readable: true, now: start), .none)
        TestSupport.expectEqual(setup.returnedToJot(readable: true, now: start), .none)
        TestSupport.expect(!setup.shouldCheck(panelOpen: true, sectionVisible: true), "idle never checks")

        // Access already there: learn straight away, no System Settings.
        TestSupport.expectEqual(setup.allowAccess(readable: true, now: start), .learn)
        TestSupport.expectEqual(setup.phase, .idle)

        // No access: open System Settings and the panel, then wait.
        TestSupport.expectEqual(setup.allowAccess(readable: false, now: start), .openSettings)
        TestSupport.expectEqual(setup.phase, .waiting(since: start))
        TestSupport.expect(!setup.restartSuggested, "no restart line at first")
        TestSupport.expect(setup.shouldCheck(panelOpen: true, sectionVisible: false), "checks while the panel is up")
        TestSupport.expect(setup.shouldCheck(panelOpen: false, sectionVisible: true), "checks while the section shows")
        TestSupport.expect(!setup.shouldCheck(panelOpen: false, sectionVisible: false), "no checks nobody can see")
        TestSupport.expectEqual(setup.check(readable: false, now: start + 1), .none)
        TestSupport.expectEqual(setup.check(readable: false, now: start + 2), .none)
        TestSupport.expect(setup.isWaiting, "still waiting")
        // The switch goes on: learn, once.
        TestSupport.expectEqual(setup.check(readable: true, now: start + 3), .learn)
        TestSupport.expectEqual(setup.phase, .idle)
        TestSupport.expectEqual(setup.check(readable: true, now: start + 4), .none)

        // Cancel stops waiting.
        _ = setup.allowAccess(readable: false, now: start)
        setup.cancel()
        TestSupport.expectEqual(setup.phase, .idle)
        TestSupport.expectEqual(setup.check(readable: true, now: start + 1), .none)
    }

    /// Back in Jott without access suggests a restart; the next working check
    /// still learns; an hour without access stops the checks.
    private static func accessSetupRestartAndStop() {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var setup = PersonalStyleAccessSetup()
        _ = setup.allowAccess(readable: false, now: start)
        // Jott becoming active without having left (at launch) is not a return.
        TestSupport.expectEqual(setup.returnedToJot(readable: false, now: start + 1), .none)
        TestSupport.expect(!setup.restartSuggested, "no restart line before leaving Jott")
        setup.jotResigned()
        TestSupport.expectEqual(setup.returnedToJot(readable: false, now: start + 20), .none)
        TestSupport.expect(setup.restartSuggested, "back in Jott without access suggests a restart")
        TestSupport.expect(setup.isWaiting, "and keeps waiting")
        TestSupport.expectEqual(setup.check(readable: true, now: start + 21), .learn)
        TestSupport.expect(!setup.restartSuggested, "learning clears the restart line")

        // Coming back with access learns at once.
        _ = setup.allowAccess(readable: false, now: start)
        TestSupport.expectEqual(setup.returnedToJot(readable: true, now: start + 5), .learn)
        TestSupport.expect(!setup.restartSuggested, "no restart line once it works")

        // "Open System Settings" again starts over without the restart line.
        _ = setup.allowAccess(readable: false, now: start)
        setup.jotResigned()
        _ = setup.returnedToJot(readable: false, now: start + 5)
        TestSupport.expect(setup.restartSuggested, "restart line shown")
        TestSupport.expectEqual(setup.allowAccess(readable: false, now: start + 6), .openSettings)
        TestSupport.expect(!setup.restartSuggested, "a fresh start hides the restart line")
        TestSupport.expectEqual(setup.returnedToJot(readable: false, now: start + 7), .none)
        TestSupport.expect(!setup.restartSuggested, "and needs leaving Jott again")

        // Resigning while idle means nothing.
        setup.cancel()
        setup.jotResigned()
        TestSupport.expect(!setup.leftJot, "idle ignores other apps")

        // An hour without access: stop checking.
        let lifetime = PersonalStyleAccessSetup.pendingLifetime
        _ = setup.allowAccess(readable: false, now: start)
        TestSupport.expectEqual(setup.check(readable: false, now: start + lifetime), .none)
        TestSupport.expectEqual(setup.check(readable: false, now: start + lifetime + 1), .stop)
        TestSupport.expectEqual(setup.phase, .idle)
    }

    /// A relaunch within the hour carries on; older or missing starts do nothing.
    private static func accessSetupResumesAtLaunch() {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let lifetime = PersonalStyleAccessSetup.pendingLifetime

        var result = PersonalStyleAccessSetup.resume(requestedAt: nil, now: now, readable: true)
        TestSupport.expectEqual(result.resume, .nothing)
        TestSupport.expectEqual(result.setup.phase, .idle)

        // "Quit & Reopen" after switching Jott on: learn.
        result = PersonalStyleAccessSetup.resume(requestedAt: now - 30, now: now, readable: true)
        TestSupport.expectEqual(result.resume, .learn)
        TestSupport.expectEqual(result.setup.phase, .idle)

        // Restarted but still no access: keep waiting from the original start.
        result = PersonalStyleAccessSetup.resume(requestedAt: now - 30, now: now, readable: false)
        TestSupport.expectEqual(result.resume, .wait)
        TestSupport.expectEqual(result.setup.phase, .waiting(since: now - 30))
        TestSupport.expect(!result.setup.restartSuggested, "a fresh copy has nothing to restart for yet")
        var setup = result.setup
        // Launching makes Jott active: not a return from System Settings.
        TestSupport.expectEqual(setup.returnedToJot(readable: false, now: now), .none)
        TestSupport.expect(!setup.restartSuggested, "no restart line straight after a restart")
        TestSupport.expectEqual(setup.check(readable: true, now: now + 1), .learn)

        // Relaunching does not renew the hour.
        result = PersonalStyleAccessSetup.resume(requestedAt: now - lifetime + 10, now: now, readable: false)
        setup = result.setup
        TestSupport.expectEqual(setup.check(readable: false, now: now + 11), .stop)

        // Too old, or from the future (clock change): forget it, even with access.
        result = PersonalStyleAccessSetup.resume(requestedAt: now - lifetime - 1, now: now, readable: true)
        TestSupport.expectEqual(result.resume, .expired)
        TestSupport.expectEqual(result.setup.phase, .idle)
        result = PersonalStyleAccessSetup.resume(requestedAt: now + 60, now: now, readable: true)
        TestSupport.expectEqual(result.resume, .expired)
    }

    /// The remembered start is one date under its own key.
    private static func accessPendingIsRemembered() {
        let suite = "jot-tests-access-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let pending = PersonalStyleAccessPending(defaults: defaults)
        TestSupport.expect(pending.requestedAt == nil, "nothing remembered at first")
        let date = Date(timeIntervalSinceReferenceDate: 800_000_000)
        pending.remember(date)
        TestSupport.expectEqual(pending.requestedAt, date)
        TestSupport.expectEqual(defaults.object(forKey: "personal_style_access_requested_at") as? Date, date)
        pending.clear()
        TestSupport.expect(pending.requestedAt == nil, "cleared")
    }
}

/// A small deterministic random generator for the decoder's fuzzing.
struct SplitMix {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
