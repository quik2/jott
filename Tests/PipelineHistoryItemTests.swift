import Foundation

/// The run-log row codec (app name, bundle identifier, recording length) and
/// the "frontmost app is this app" rule. Synthetic values only.
enum PipelineHistoryItemTests {
    static func run() {
        targetAppResolution()
        audioSecondsFromSummary()
        roundTripWithNewFields()
        roundTripWithoutNewFields()
        olderRows()
    }

    private static let ownPID: Int32 = 4242
    private static let ownBundle = "com.example.dictation"

    private static func targetAppResolution() {
        TestSupport.expectEqual(
            DictationTargetApp.resolve(
                name: "Notes",
                bundleIdentifier: "com.example.notes",
                processIdentifier: 100,
                ownProcessIdentifier: ownPID,
                ownBundleIdentifier: ownBundle
            ),
            DictationTargetApp(name: "Notes", bundleIdentifier: "com.example.notes")
        )
        TestSupport.expect(
            DictationTargetApp.resolve(
                name: "Dictation",
                bundleIdentifier: ownBundle,
                processIdentifier: ownPID,
                ownProcessIdentifier: ownPID,
                ownBundleIdentifier: ownBundle
            ) == nil,
            "This app itself in front: nothing recorded"
        )
        TestSupport.expect(
            DictationTargetApp.resolve(
                name: "Dictation",
                bundleIdentifier: ownBundle,
                processIdentifier: 101,
                ownProcessIdentifier: ownPID,
                ownBundleIdentifier: ownBundle
            ) == nil,
            "Another copy of this app (same bundle identifier): nothing recorded"
        )
        TestSupport.expect(
            DictationTargetApp.resolve(
                name: "Dictation Dev",
                bundleIdentifier: "com.example.other",
                processIdentifier: ownPID,
                ownProcessIdentifier: ownPID,
                ownBundleIdentifier: nil
            ) == nil,
            "Same process, whatever its bundle identifier: nothing recorded"
        )
        TestSupport.expect(
            DictationTargetApp.resolve(
                name: "",
                bundleIdentifier: nil,
                processIdentifier: 100,
                ownProcessIdentifier: ownPID,
                ownBundleIdentifier: ownBundle
            ) == nil,
            "Nothing identifies the app: nothing recorded"
        )
        TestSupport.expectEqual(
            DictationTargetApp.resolve(
                name: nil,
                bundleIdentifier: "com.example.tool",
                processIdentifier: 100,
                ownProcessIdentifier: ownPID,
                ownBundleIdentifier: ownBundle
            ),
            DictationTargetApp(name: nil, bundleIdentifier: "com.example.tool")
        )
        TestSupport.expectEqual(
            DictationTargetApp.resolve(
                name: "Tool",
                bundleIdentifier: "",
                processIdentifier: 100,
                ownProcessIdentifier: ownPID,
                ownBundleIdentifier: nil
            ),
            DictationTargetApp(name: "Tool", bundleIdentifier: nil)
        )
    }

    private static func audioSecondsFromSummary() {
        let timings = DictationTimings(
            audioSeconds: 52_640.0 / 16_000.0, // 3.29 s of samples
            modelWaitMs: 0,
            audioDecodeMs: 1,
            whisperMs: 300,
            rulesMs: 0.2,
            pasteMs: 30
        )
        TestSupport.expectEqual(DictationTimings.audioSeconds(inSummary: timings.summary), 3.29)
        TestSupport.expectEqual(
            DictationTimings.audioSeconds(inSummary: "audio 4.8 s · model wait 0.0 ms · decode 1.7 ms"),
            4.8
        )
        TestSupport.expectEqual(DictationTimings.audioSeconds(inSummary: "audio 12.00 s"), 12.0)
        TestSupport.expect(DictationTimings.audioSeconds(inSummary: "") == nil, "Empty: no length")
        TestSupport.expect(DictationTimings.audioSeconds(inSummary: "Done") == nil, "Old label: no length")
        TestSupport.expect(
            DictationTimings.audioSeconds(inSummary: "audio transcribed in 2s") == nil,
            "Old label starting with \"audio \": no length"
        )
        TestSupport.expect(DictationTimings.audioSeconds(inSummary: "audio -1.0 s") == nil, "Negative: no length")
        TestSupport.expect(DictationTimings.audioSeconds(inSummary: "audio 1.0 sec") == nil, "Other unit: no length")
    }

    private static func roundTripWithNewFields() {
        let id = UUID()
        let timestamp = Date(timeIntervalSince1970: 1_800_000_000)
        let item = PipelineHistoryItem(
            id: id,
            timestamp: timestamp,
            rawTranscript: "synthetic raw text",
            cleanedTranscript: "Synthetic raw text.",
            status: "Transcribed and cleaned up",
            timings: "audio 3.29 s · model wait 0.0 ms · decode 1.0 ms · whisper 300 ms · rules 0.2 ms",
            customVocabulary: "Zephyrine",
            audioFileName: "sample.wav",
            targetApp: DictationTargetApp(name: "Notes", bundleIdentifier: "com.example.notes")
        )
        let row = PipelineHistoryRow(item: item)
        TestSupport.expectEqual(row.contextAppName, "Notes")
        TestSupport.expectEqual(row.contextBundleIdentifier, "com.example.notes")
        TestSupport.expectEqual(row.debugStatus, item.timings)

        let decoded = row.makeItem()
        TestSupport.expectEqual(decoded.id, id)
        TestSupport.expectEqual(decoded.timestamp, timestamp)
        TestSupport.expectEqual(decoded.rawTranscript, item.rawTranscript)
        TestSupport.expectEqual(decoded.cleanedTranscript, item.cleanedTranscript)
        TestSupport.expectEqual(decoded.status, item.status)
        TestSupport.expectEqual(decoded.timings, item.timings)
        TestSupport.expectEqual(decoded.customVocabulary, item.customVocabulary)
        TestSupport.expectEqual(decoded.audioFileName, item.audioFileName)
        TestSupport.expectEqual(decoded.targetApp, item.targetApp)
        TestSupport.expectEqual(decoded.audioSeconds, 3.29)
        TestSupport.expectEqual(PipelineHistoryRow(item: decoded), row)
    }

    private static func roundTripWithoutNewFields() {
        let item = PipelineHistoryItem(
            timestamp: Date(timeIntervalSince1970: 1_800_000_000),
            rawTranscript: "",
            cleanedTranscript: "",
            status: "Error: synthetic failure",
            timings: "",
            customVocabulary: ""
        )
        let row = PipelineHistoryRow(item: item)
        TestSupport.expect(row.contextAppName == nil, "No app: name column empty")
        TestSupport.expect(row.contextBundleIdentifier == nil, "No app: bundle column empty")

        let decoded = row.makeItem()
        TestSupport.expect(decoded.targetApp == nil, "No app after decoding")
        TestSupport.expect(decoded.audioSeconds == nil, "No length without timings")
        TestSupport.expect(decoded.isError, "Status kept")
    }

    /// Rows written before this change: app columns missing (or empty),
    /// timings missing or holding an old debug label.
    private static func olderRows() {
        let legacy = PipelineHistoryRow(
            id: UUID(),
            timestamp: nil,
            rawTranscript: nil,
            postProcessedTranscript: "Old text.",
            postProcessingStatus: nil,
            debugStatus: "Processed by remote model",
            customVocabulary: nil,
            audioFileName: nil,
            contextAppName: nil,
            contextBundleIdentifier: nil
        ).makeItem()
        TestSupport.expect(legacy.targetApp == nil, "Missing app columns: nil")
        TestSupport.expect(legacy.audioSeconds == nil, "Old debug label: no length")
        TestSupport.expectEqual(legacy.timings, "")
        TestSupport.expectEqual(legacy.cleanedTranscript, "Old text.")
        TestSupport.expectEqual(legacy.rawTranscript, "")
        TestSupport.expectEqual(legacy.customVocabulary, "")

        let oneDecimal = PipelineHistoryRow(
            id: UUID(),
            timestamp: Date(timeIntervalSince1970: 1_800_000_000),
            rawTranscript: "a",
            postProcessedTranscript: "A.",
            postProcessingStatus: "Transcribed and cleaned up",
            debugStatus: "audio 4.8 s · model wait 0.0 ms · decode 1.7 ms · whisper 334 ms · rules 0.4 ms",
            customVocabulary: "",
            audioFileName: "old.wav",
            contextAppName: "",
            contextBundleIdentifier: ""
        ).makeItem()
        TestSupport.expect(oneDecimal.targetApp == nil, "Empty app columns: nil")
        TestSupport.expectEqual(oneDecimal.audioSeconds, 4.8)

        let nameOnly = PipelineHistoryRow(
            id: UUID(),
            timestamp: nil,
            rawTranscript: nil,
            postProcessedTranscript: nil,
            postProcessingStatus: nil,
            debugStatus: nil,
            customVocabulary: nil,
            audioFileName: nil,
            contextAppName: "Editor",
            contextBundleIdentifier: nil
        ).makeItem()
        TestSupport.expectEqual(nameOnly.targetApp, DictationTargetApp(name: "Editor", bundleIdentifier: nil))
    }
}
