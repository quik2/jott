import Foundation

/// Undo after cancel: a cancelled dictation of at least `minimumSeconds` keeps
/// its audio for `offerSeconds`, while the pill offers "Undo". Pure state, so
/// the decisions are tested; AppState owns the files and the pill.
///
/// Every way out returns the kept recording so its caller deletes the file:
/// the offer expires, the card is closed, a new dictation starts (it
/// supersedes the offer), or the app quits. Only `takeForUndo` hands it back
/// for transcription instead.
struct CancelledDictationUndo: Equatable {
    static let minimumSeconds: Double = 1.0
    static let offerSeconds: TimeInterval = 5

    /// One cancelled recording.
    struct File: Equatable {
        /// The recording (a temporary file or one in the audio folder).
        let fileURL: URL
        let seconds: Double
    }

    /// One offer: every recording a single cancel kept, oldest first (Esc
    /// with several dictations transcribing keeps them all), behind one Undo.
    struct Kept: Equatable {
        let files: [File]
        let offeredAt: Date
        /// Identifies this offer to the pill's card and the expiry timer.
        let token: UUID

        var fileURLs: [URL] { files.map(\.fileURL) }
    }

    private(set) var kept: Kept?

    /// Long enough to be worth an Undo; shorter cancels are thrown away as before.
    static func shouldKeep(seconds: Double?) -> Bool {
        guard let seconds, seconds.isFinite else { return false }
        return seconds >= minimumSeconds
    }

    /// Offers `files` (oldest first) for undo. Returns a previous offer it
    /// replaced (to delete), or nil. An empty list offers nothing.
    mutating func keep(files: [File], at now: Date, token: UUID = UUID()) -> Kept? {
        let previous = kept
        kept = files.isEmpty ? nil : Kept(files: files, offeredAt: now, token: token)
        return previous
    }

    /// One recording.
    mutating func keep(fileURL: URL, seconds: Double, at now: Date, token: UUID = UUID()) -> Kept? {
        keep(files: [File(fileURL: fileURL, seconds: seconds)], at: now, token: token)
    }

    func isOffered(token: UUID, at now: Date) -> Bool {
        guard let kept, kept.token == token else { return false }
        return now.timeIntervalSince(kept.offeredAt) < Self.offerSeconds
    }

    /// Undo pressed: the recordings to transcribe, in order, or nil when that offer is
    /// gone (expired, superseded or already taken).
    mutating func takeForUndo(token: UUID, at now: Date) -> Kept? {
        guard isOffered(token: token, at: now) else { return nil }
        defer { kept = nil }
        return kept
    }

    /// The timer fired or the card was closed: the recording to delete, if
    /// it is still this offer's.
    mutating func discard(token: UUID) -> Kept? {
        guard let kept, kept.token == token else { return nil }
        self.kept = nil
        return kept
    }

    /// A new dictation started, or the app is quitting: whatever is kept goes.
    mutating func supersede() -> Kept? {
        defer { kept = nil }
        return kept
    }
}
