import Foundation

enum HistoryRetentionTests {
    static func run() {
        testCutoffs()
        testPersistence()
        testAudioKeptForNewestAndRetryable()
    }

    private static func testCutoffs() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 24 * 60 * 60
        TestSupport.expectEqual(HistoryRetention.oneDay.cutoffDate(now: now), now.addingTimeInterval(-day))
        TestSupport.expectEqual(HistoryRetention.sevenDays.cutoffDate(now: now), now.addingTimeInterval(-7 * day))
        TestSupport.expectEqual(HistoryRetention.thirtyDays.cutoffDate(now: now), now.addingTimeInterval(-30 * day))
        TestSupport.expectEqual(HistoryRetention.forever.cutoffDate(now: now), nil)
        TestSupport.expectEqual(HistoryRetention.allCases.map(\.title), ["1 day", "7 days", "30 days", "Forever"])
        TestSupport.expectEqual(HistoryRetention.sweepInterval, 3600)
    }

    private static func testPersistence() {
        let suiteName = "JotTests.HistoryRetention.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        TestSupport.expectEqual(HistoryRetention.load(from: defaults), .sevenDays)
        for retention in HistoryRetention.allCases {
            retention.save(to: defaults)
            TestSupport.expectEqual(HistoryRetention.load(from: defaults), retention)
        }
        defaults.set("bogus", forKey: HistoryRetention.storageKey)
        TestSupport.expectEqual(HistoryRetention.load(from: defaults), .sevenDays)
    }

    private static func testAudioKeptForNewestAndRetryable() {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        func row(_ i: Int, text: String = "Hello there.", status: String = "Transcribed and cleaned up",
                 seconds: Double = 4, audio: Bool = true) -> PipelineHistoryItem {
            PipelineHistoryItem(timestamp: base.addingTimeInterval(Double(i)), rawTranscript: text,
                                cleanedTranscript: text, status: status,
                                timings: String(format: "audio %.2f s", seconds), customVocabulary: "",
                                audioFileName: audio ? "a\(i).wav" : nil)
        }
        // 25 rows with text: the 5 oldest lose their audio, the newest 20 keep it.
        let rows = (0..<25).map { row($0) }
        let released = HistoryAudioPolicy.rowsReleasingAudio(rows.shuffled())
        TestSupport.expectEqual(Set(released.compactMap(\.audioFileName)), Set((0..<5).map { "a\($0).wav" }))
        // Old rows that can still be retried keep their recording; short empty
        // ones (never shown) and rows without audio do not count.
        let old = [row(-3, text: "", status: "Nothing heard"),
                   row(-2, text: "", status: "Error: failed"),
                   row(-1, text: "", status: "Nothing heard", seconds: 1),
                   row(-4, audio: false)]
        let released2 = HistoryAudioPolicy.rowsReleasingAudio(rows + old)
        TestSupport.expectEqual(Set(released2.compactMap(\.audioFileName)),
                                Set((0..<5).map { "a\($0).wav" } + ["a-1.wav"]))
        // Twenty or fewer rows: nothing released.
        TestSupport.expectEqual(HistoryAudioPolicy.rowsReleasingAudio(Array(rows.prefix(20))).count, 0)
    }
}
