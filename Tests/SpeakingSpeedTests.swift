import Foundation

/// Speaking speed counts time spent speaking (SpeechTime), not time the
/// microphone was open, and leaves out entries whose rate no one can speak.
enum SpeakingSpeedTests {
    static func run() {
        voicedSecondsOfSilenceAndTone()
        voicedSecondsBridgesWordGaps()
        speechSecondsRoundTrip()
        mostlySilentDictationDoesNotDragTheAverage()
        olderEntriesWithoutSpeechTime()
    }

    private static let rate = 16_000.0

    private static func tone(_ seconds: Double, amplitude: Float = 0.2) -> [Float] {
        (0..<Int(seconds * rate)).map { amplitude * sin(Float($0) * 2 * .pi * 220 / Float(rate)) }
    }

    private static func quiet(_ seconds: Double, level: Float = 0.0005) -> [Float] {
        (0..<Int(seconds * rate)).map { _ in Float.random(in: -level...level) }
    }

    private static func voicedSecondsOfSilenceAndTone() {
        TestSupport.expectEqual(SpeechTime.voicedSeconds(samples: [], sampleRate: rate), 0)
        TestSupport.expectEqual(SpeechTime.voicedSeconds(samples: [Float](repeating: 0, count: 64_000), sampleRate: rate), 0)
        TestSupport.expect(SpeechTime.voicedSeconds(samples: quiet(4), sampleRate: rate) < 0.2, "room noise is not speech")
        // 2 s of "speech" inside 60 s of quiet: about 2 s, not 62.
        let samples = quiet(30) + tone(2) + quiet(30)
        TestSupport.expectApproximatelyEqual(SpeechTime.voicedSeconds(samples: samples, sampleRate: rate), 2, accuracy: 0.1)
        // Speech from start to end still counts whole.
        TestSupport.expectApproximatelyEqual(SpeechTime.voicedSeconds(samples: tone(3), sampleRate: rate), 3, accuracy: 0.1)
    }

    private static func voicedSecondsBridgesWordGaps() {
        // Words with 0.2 s gaps are one stretch; a 3 s pause is not counted.
        let words = tone(0.5) + quiet(0.2) + tone(0.5) + quiet(0.2) + tone(0.5)
        let samples = quiet(1) + words + quiet(3) + words + quiet(1)
        TestSupport.expectApproximatelyEqual(SpeechTime.voicedSeconds(samples: samples, sampleRate: rate), 3.8, accuracy: 0.15)
    }

    private static func speechSecondsRoundTrip() {
        var timings = DictationTimings(audioSeconds: 64.2, modelWaitMs: 0, audioDecodeMs: 1, whisperMs: 300, rulesMs: 0.4)
        TestSupport.expectEqual(DictationTimings.speechSeconds(inSummary: timings.summary), nil)
        timings.speechSeconds = 2.06
        TestSupport.expect(timings.summary.hasPrefix("audio 64.20 s · speech 2.06 s · model wait"), timings.summary)
        TestSupport.expectEqual(DictationTimings.audioSeconds(inSummary: timings.summary), 64.2)
        TestSupport.expectEqual(DictationTimings.speechSeconds(inSummary: timings.summary), 2.06)
        let item = PipelineHistoryItem(timestamp: Date(), rawTranscript: "a", cleanedTranscript: "a",
                                       status: "ok", timings: timings.summary, customVocabulary: "")
        TestSupport.expectEqual(item.speechSeconds, 2.06)
        TestSupport.expectEqual(JotHistoryMapping.entry(from: item)?.speechSeconds, 2.06)
    }

    private static func mostlySilentDictationDoesNotDragTheAverage() {
        let now = Date()
        // Two normal dictations at 150 wpm and one hands-free minute with five words.
        let entries = [
            DictationEntry(date: now, text: "", audioSeconds: 12, speechSeconds: 10, words: 25),
            DictationEntry(date: now, text: "", audioSeconds: 8, speechSeconds: 8, words: 20),
            DictationEntry(date: now, text: "", audioSeconds: 75, speechSeconds: 2, words: 5),
        ]
        let stats = JotInsights.stats(for: entries)
        TestSupport.expectEqual(stats.wordsPerMinute, 150)
        TestSupport.expectEqual(stats.words, 50)
        // The old definition (recording length) would have said 32 wpm.
    }

    private static func olderEntriesWithoutSpeechTime() {
        let now = Date()
        // Rows written before speech time: their recording length is used,
        // and one that was mostly silence (4 wpm) is left out of the speed.
        let entries = [
            DictationEntry(date: now, text: "", audioSeconds: 10, words: 25),
            DictationEntry(date: now, text: "", audioSeconds: 90, words: 6),
        ]
        let stats = JotInsights.stats(for: entries)
        TestSupport.expectEqual(stats.wordsPerMinute, 150)
        TestSupport.expectEqual(stats.words, 31)
        TestSupport.expectEqual(JotInsights.speakingSeconds(of: entries[1]), nil)
        // Speech measured as 0 s (quieter than the floor): the length is used.
        let quiet = DictationEntry(date: now, text: "", audioSeconds: 10, speechSeconds: 0, words: 25)
        TestSupport.expectEqual(JotInsights.speakingSeconds(of: quiet), 10)
        // Nothing timed at all: no speed.
        TestSupport.expectEqual(JotInsights.stats(for: [DictationEntry(date: now, text: "", words: 3)]).wordsPerMinute, nil)
    }
}
