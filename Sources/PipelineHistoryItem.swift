import Foundation

/// One dictation in the run log. Stored in the `PipelineHistoryEntry` Core Data
/// entity through `PipelineHistoryRow` (the entity keeps the older context and
/// prompt columns so existing stores still open).
struct PipelineHistoryItem: Identifiable {
    let id: UUID
    let timestamp: Date
    /// Whisper's text, after a trailing "press enter" command is removed.
    let rawTranscript: String
    /// What was pasted: the rule-cleaned text, or a voice macro's payload.
    let cleanedTranscript: String
    /// Outcome, or "Error: ..." when transcription failed.
    let status: String
    /// Per-stage timings in milliseconds (`DictationTimings.summary`); no text.
    /// Also carries the recording's length (see `audioSeconds`).
    let timings: String
    let customVocabulary: String
    let audioFileName: String?
    /// The app the dictation was typed into (frontmost when recording
    /// started): name and bundle identifier only. Nil when unknown, when it
    /// was this app itself, and for rows written before it was recorded.
    let targetApp: DictationTargetApp?

    init(
        id: UUID = UUID(),
        timestamp: Date,
        rawTranscript: String,
        cleanedTranscript: String,
        status: String,
        timings: String,
        customVocabulary: String,
        audioFileName: String? = nil,
        targetApp: DictationTargetApp? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.rawTranscript = rawTranscript
        self.cleanedTranscript = cleanedTranscript
        self.status = status
        self.timings = timings
        self.customVocabulary = customVocabulary
        self.audioFileName = audioFileName
        self.targetApp = targetApp
    }

    var isError: Bool {
        status.hasPrefix("Error:")
    }

    /// Length of the transcribed recording in seconds (sample count over
    /// sample rate, kept to two decimals in `timings`). Nil for failed runs
    /// and rows without timings.
    var audioSeconds: Double? {
        DictationTimings.audioSeconds(inSummary: timings)
    }

    /// Time spent speaking, when the row recorded it.
    var speechSeconds: Double? {
        DictationTimings.speechSeconds(inSummary: timings)
    }
}

/// The `PipelineHistoryEntry` columns this app reads and writes, as plain
/// values, so the mapping to and from an item is testable without Core Data.
/// Column names are the frozen Core Data attribute names; the app columns are
/// the context-capture era's `contextAppName` and `contextBundleIdentifier`.
struct PipelineHistoryRow: Equatable {
    var id: UUID
    var timestamp: Date?
    var rawTranscript: String?
    var postProcessedTranscript: String?
    var postProcessingStatus: String?
    var debugStatus: String?
    var customVocabulary: String?
    var audioFileName: String?
    var contextAppName: String?
    var contextBundleIdentifier: String?

    init(
        id: UUID,
        timestamp: Date?,
        rawTranscript: String?,
        postProcessedTranscript: String?,
        postProcessingStatus: String?,
        debugStatus: String?,
        customVocabulary: String?,
        audioFileName: String?,
        contextAppName: String?,
        contextBundleIdentifier: String?
    ) {
        self.id = id
        self.timestamp = timestamp
        self.rawTranscript = rawTranscript
        self.postProcessedTranscript = postProcessedTranscript
        self.postProcessingStatus = postProcessingStatus
        self.debugStatus = debugStatus
        self.customVocabulary = customVocabulary
        self.audioFileName = audioFileName
        self.contextAppName = contextAppName
        self.contextBundleIdentifier = contextBundleIdentifier
    }

    init(item: PipelineHistoryItem) {
        self.init(
            id: item.id,
            timestamp: item.timestamp,
            rawTranscript: item.rawTranscript,
            postProcessedTranscript: item.cleanedTranscript,
            postProcessingStatus: item.status,
            debugStatus: item.timings,
            customVocabulary: item.customVocabulary,
            audioFileName: item.audioFileName,
            contextAppName: item.targetApp?.name,
            contextBundleIdentifier: item.targetApp?.bundleIdentifier
        )
    }

    /// Missing values (older rows) become empty text or nil.
    func makeItem() -> PipelineHistoryItem {
        let debugStatus = debugStatus ?? ""
        let appName = contextAppName.flatMap { $0.isEmpty ? nil : $0 }
        let bundleIdentifier = contextBundleIdentifier.flatMap { $0.isEmpty ? nil : $0 }
        let targetApp = appName == nil && bundleIdentifier == nil
            ? nil
            : DictationTargetApp(name: appName, bundleIdentifier: bundleIdentifier)
        return PipelineHistoryItem(
            id: id,
            timestamp: timestamp ?? Date(),
            rawTranscript: rawTranscript ?? "",
            cleanedTranscript: postProcessedTranscript ?? "",
            status: postProcessingStatus ?? "",
            // Rows from before on-device transcription hold a debug label here, not timings.
            timings: debugStatus.hasPrefix("audio ") ? debugStatus : "",
            customVocabulary: customVocabulary ?? "",
            audioFileName: audioFileName,
            targetApp: targetApp
        )
    }
}
