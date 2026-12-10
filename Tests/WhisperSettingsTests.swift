import Foundation

enum WhisperSettingsTests {
    static func run() {
        matchesLiveServerSettings()
        threadCount()
        vocabularyPrompt()
        promptTokenizer()
        joinedText()
        timingsSummary()
    }

    /// The values the retired local whisper-server ran with.
    private static func matchesLiveServerSettings() {
        TestSupport.expectEqual(WhisperSettings.language, "en")
        TestSupport.expect(WhisperSettings.suppressNonSpeechTokens, "Non-speech tokens are suppressed")
        // Timestamps on, token timestamps on, 60-character segments: the
        // server's defaults, which make the words match it exactly.
        TestSupport.expect(!WhisperSettings.noTimestamps, "Timestamps stay on")
        TestSupport.expect(WhisperSettings.tokenTimestamps, "Token timestamps are on")
        TestSupport.expectEqual(WhisperSettings.maxSegmentLength, 60)
        TestSupport.expect(!WhisperSettings.splitOnWord, "Segments split on tokens")
        TestSupport.expect(WhisperSettings.noContext, "No context between windows")
        TestSupport.expectEqual(WhisperSettings.greedyBestOf, 2)
        TestSupport.expectEqual(WhisperSettings.temperatureIncrement, 0.2)
        TestSupport.expectEqual(WhisperSettings.vadThreshold, 0.35)
        TestSupport.expectEqual(WhisperSettings.vadSpeechPadMs, 400)
        TestSupport.expectEqual(WhisperSettings.vadMinSpeechDurationMs, 100)
        TestSupport.expectEqual(WhisperSettings.vadMinSilenceDurationMs, 100)
        TestSupport.expectEqual(WhisperSettings.greedyBestOf, 2)
        TestSupport.expectEqual(WhisperSettings.temperature, 0)
        TestSupport.expectEqual(WhisperSettings.sampleRate, 16_000)
    }

    private static func threadCount() {
        TestSupport.expectEqual(WhisperSettings.threadCount(performanceCores: 12, activeProcessors: 16), 8)
        TestSupport.expectEqual(WhisperSettings.threadCount(performanceCores: 4, activeProcessors: 8), 4)
        TestSupport.expectEqual(WhisperSettings.threadCount(performanceCores: nil, activeProcessors: 6), 6)
        TestSupport.expectEqual(WhisperSettings.threadCount(performanceCores: 0, activeProcessors: 0), 1)
        let current = WhisperSettings.currentThreadCount()
        TestSupport.expect(current >= 1 && current <= 8, "Thread count stays between 1 and 8")
    }

    private static func vocabularyPrompt() {
        TestSupport.expect(WhisperSettings.initialPrompt(fromVocabulary: "") == nil, "Empty vocabulary gives no prompt")
        TestSupport.expect(WhisperSettings.initialPrompt(fromVocabulary: " ,\n; ") == nil, "Separators only give no prompt")

        // One ordinary, punctuated sentence, never a bare list.
        TestSupport.expectEqual(WhisperSettings.initialPrompt(fromVocabulary: "Jott"), "I talked about Jott.")
        TestSupport.expectEqual(WhisperSettings.initialPrompt(fromVocabulary: "Jott\nSlack"), "I talked about Jott and Slack.")
        TestSupport.expectEqual(
            WhisperSettings.initialPrompt(fromVocabulary: "Quillwort, Brannick\nZephyrine; quillwort"),
            "I talked about Quillwort, Brannick and Zephyrine."
        )
        TestSupport.expectEqual(
            WhisperSettings.initialPrompt(fromVocabulary: "  New York City \r\n  Ada Lovelace,"),
            "I talked about New York City and Ada Lovelace."
        )
        // A term that ends a sentence itself gets no second full stop.
        TestSupport.expectEqual(WhisperSettings.initialPrompt(fromVocabulary: "Acme Inc."), "I talked about Acme Inc.")
        TestSupport.expectEqual(WhisperSettings.initialPrompt(fromVocabulary: "jot"), "I talked about jot.")

        TestSupport.expectEqual(
            WhisperSettings.vocabularyTerms(fromVocabulary: "Ada\tLovelace,  Grace   Hopper"),
            ["Ada Lovelace", "Grace Hopper"]
        )

        // Capped: whole terms in the order given, never cut mid-word.
        let many = (1...100).map { "Term\($0)" }.joined(separator: ", ")
        let cappedTerms = WhisperSettings.vocabularyTerms(fromVocabulary: many)
        TestSupport.expectEqual(cappedTerms.count, WhisperSettings.maxVocabularyTerms)
        TestSupport.expectEqual(cappedTerms.first, "Term1")
        TestSupport.expectEqual(cappedTerms.last, "Term\(WhisperSettings.maxVocabularyTerms)")
        let cappedPrompt = WhisperSettings.initialPrompt(fromVocabulary: many) ?? ""
        TestSupport.expect(cappedPrompt.hasSuffix(" and Term\(WhisperSettings.maxVocabularyTerms)."), "The prompt ends with the last kept term")

        let long = (1...60).map { "Supercalifragilistic\($0)" }.joined(separator: "\n")
        let longTerms = WhisperSettings.vocabularyTerms(fromVocabulary: long)
        TestSupport.expect(longTerms.joined(separator: ", ").count <= WhisperSettings.maxPromptCharacters, "Terms stay under the character cap")
        TestSupport.expectEqual(Array(longTerms.prefix(2)), ["Supercalifragilistic1", "Supercalifragilistic2"])
        for term in longTerms {
            TestSupport.expect(term.hasPrefix("Supercalifragilistic") && term.count > 20, "Whole terms only")
        }

        // One term longer than the whole cap is skipped, not truncated.
        let huge = String(repeating: "x", count: WhisperSettings.maxPromptCharacters + 1)
        TestSupport.expectEqual(WhisperSettings.vocabularyTerms(fromVocabulary: "\(huge), Quillwort"), ["Quillwort"])
    }

    /// Byte-pair merges by rank on a toy vocabulary, where whisper.cpp's
    /// longest-match tokenizer would split differently.
    private static func promptTokenizer() {
        let ranks: [[UInt8]: Int32] = [
            Array("a".utf8): 1, Array("b".utf8): 2, Array("c".utf8): 3, Array(" ".utf8): 4,
            Array("bc".utf8): 5, Array(".".utf8): 6, [0xC3]: 7, [0xAF]: 8, [0xC3, 0xAF]: 9,
            Array("ab".utf8): 10, Array(" a".utf8): 11, Array(" ab".utf8): 20,
        ]
        let tokenizer = WhisperPromptTokenizer(ranks: ranks)
        // "bc" has the lower rank, so it merges first: a + bc, not ab + c
        // (the longest match from the left).
        TestSupport.expectEqual(tokenizer.encode("abc"), [1, 5])
        // A leading space belongs to the word: " " + "ab", then " ab".
        TestSupport.expectEqual(tokenizer.encode(" ab"), [20])
        TestSupport.expectEqual(tokenizer.encode("ab ab."), [10, 20, 6])
        TestSupport.expectEqual(tokenizer.encode("\u{EF}"), [9])
        TestSupport.expectEqual(tokenizer.encode(""), [])
        TestSupport.expect(tokenizer.encode("az") == nil, "A byte with no token gives nil")
    }

    private static func joinedText() {
        TestSupport.expectEqual(WhisperSettings.joinedText([]), "")
        // whisper-server's `text`: every segment followed by a new line; the
        // ends trimmed as the old client stored it.
        TestSupport.expectEqual(WhisperSettings.joinedText([" Hello there."]), "Hello there.")
        TestSupport.expectEqual(
            WhisperSettings.joinedText([" Hello there, this is a long", " sentence that wraps.", " How are you?"]),
            "Hello there, this is a long\n sentence that wraps.\n How are you?"
        )
        TestSupport.expectEqual(WhisperSettings.joinedText(["  \n"]), "")
        TestSupport.expectEqual(WhisperSettings.joinedText(["", " Hi."]), "Hi.")
    }

    private static func timingsSummary() {
        var timings = DictationTimings(
            audioSeconds: 4.84,
            modelWaitMs: 0.02,
            audioDecodeMs: 1.7,
            whisperMs: 334.4,
            rulesMs: 0.41
        )
        TestSupport.expectEqual(
            timings.summary,
            "audio 4.84 s · model wait 0.0 ms · decode 1.7 ms · whisper 334 ms · rules 0.4 ms"
        )
        timings.pasteMs = 35.2
        TestSupport.expectEqual(
            timings.summary,
            "audio 4.84 s · model wait 0.0 ms · decode 1.7 ms · whisper 334 ms · rules 0.4 ms · paste 35 ms"
        )
        TestSupport.expectEqual(DictationTimings.format(-3), "0.0 ms")
        TestSupport.expectEqual(DictationTimings.format(10), "10 ms")
    }
}
