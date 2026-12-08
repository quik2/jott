import Foundation

/// Undo after cancel (Sources/Transcription/CancelledDictation.swift): which
/// cancels keep their audio, for how long, and what ends the offer.
enum CancelledDictationTests {
    static func run() {
        lengthThreshold()
        undoWithinTheWindow()
        expiry()
        closingTheCard()
        newDictationSupersedes()
        aSecondCancelReplacesTheFirst()
        oneCancelKeepsSeveralRecordings()
    }

    private static let t0 = Date(timeIntervalSince1970: 1_000_000)
    private static let file = URL(fileURLWithPath: "/tmp/cancelled.wav")

    private static func lengthThreshold() {
        TestSupport.expect(!CancelledDictationUndo.shouldKeep(seconds: nil), "Unknown length is not kept")
        TestSupport.expect(!CancelledDictationUndo.shouldKeep(seconds: 0.4), "A short cancel behaves as before")
        TestSupport.expect(!CancelledDictationUndo.shouldKeep(seconds: 0.999), "Just under a second is not kept")
        TestSupport.expect(CancelledDictationUndo.shouldKeep(seconds: 1.0), "One second is kept")
        TestSupport.expect(CancelledDictationUndo.shouldKeep(seconds: 42), "A long recording is kept")
        TestSupport.expect(!CancelledDictationUndo.shouldKeep(seconds: .nan), "Not a number is not kept")
    }

    private static func undoWithinTheWindow() {
        var undo = CancelledDictationUndo()
        let token = UUID()
        TestSupport.expect(undo.keep(fileURL: file, seconds: 2, at: t0, token: token) == nil, "Nothing replaced")
        TestSupport.expect(undo.isOffered(token: token, at: t0.addingTimeInterval(4.9)), "Offered for five seconds")
        let taken = undo.takeForUndo(token: token, at: t0.addingTimeInterval(4.9))
        TestSupport.expectEqual(taken?.fileURLs, [file])
        TestSupport.expectEqual(taken?.files.first?.seconds, 2)
        TestSupport.expect(undo.kept == nil, "Taken for undo, so nothing is left to delete")
        TestSupport.expect(undo.takeForUndo(token: token, at: t0.addingTimeInterval(5)) == nil, "Undo works once")
        TestSupport.expect(undo.discard(token: token) == nil, "The expiry timer then finds nothing")
    }

    private static func expiry() {
        var undo = CancelledDictationUndo()
        let token = UUID()
        _ = undo.keep(fileURL: file, seconds: 3, at: t0, token: token)
        TestSupport.expect(!undo.isOffered(token: token, at: t0.addingTimeInterval(5)), "Gone after five seconds")
        TestSupport.expect(undo.takeForUndo(token: token, at: t0.addingTimeInterval(5.1)) == nil, "Too late to undo")
        TestSupport.expectEqual(undo.discard(token: token)?.fileURLs, [file])
        TestSupport.expect(undo.kept == nil, "Expired audio is handed back for deletion")
    }

    private static func closingTheCard() {
        var undo = CancelledDictationUndo()
        let token = UUID()
        _ = undo.keep(fileURL: file, seconds: 3, at: t0, token: token)
        TestSupport.expect(undo.discard(token: UUID()) == nil, "Another offer's token changes nothing")
        TestSupport.expect(undo.kept != nil, "Still kept")
        TestSupport.expectEqual(undo.discard(token: token)?.fileURLs, [file])
        TestSupport.expect(undo.takeForUndo(token: token, at: t0) == nil, "Closed, so no undo")
    }

    private static func newDictationSupersedes() {
        var undo = CancelledDictationUndo()
        let token = UUID()
        _ = undo.keep(fileURL: file, seconds: 3, at: t0, token: token)
        TestSupport.expectEqual(undo.supersede()?.fileURLs, [file])
        TestSupport.expect(undo.takeForUndo(token: token, at: t0.addingTimeInterval(1)) == nil,
                           "A new dictation ends the offer")
        TestSupport.expect(undo.supersede() == nil, "Nothing more to delete")
    }

    private static func aSecondCancelReplacesTheFirst() {
        var undo = CancelledDictationUndo()
        let first = UUID(), second = UUID()
        let other = URL(fileURLWithPath: "/tmp/second.wav")
        _ = undo.keep(fileURL: file, seconds: 3, at: t0, token: first)
        let replaced = undo.keep(fileURL: other, seconds: 4, at: t0.addingTimeInterval(2), token: second)
        TestSupport.expectEqual(replaced?.fileURLs, [file])
        TestSupport.expect(undo.takeForUndo(token: first, at: t0.addingTimeInterval(3)) == nil, "The first offer is gone")
        TestSupport.expect(undo.discard(token: first) == nil, "Its timer leaves the second alone")
        TestSupport.expectEqual(undo.takeForUndo(token: second, at: t0.addingTimeInterval(6))?.fileURLs, [other])
    }

    private static func oneCancelKeepsSeveralRecordings() {
        // Esc with two dictations transcribing: both behind one Undo, oldest first.
        var undo = CancelledDictationUndo()
        let token = UUID()
        let second = URL(fileURLWithPath: "/tmp/second.wav")
        _ = undo.keep(files: [.init(fileURL: file, seconds: 31), .init(fileURL: second, seconds: 30)], at: t0, token: token)
        TestSupport.expectEqual(undo.takeForUndo(token: token, at: t0.addingTimeInterval(1))?.fileURLs, [file, second])
        // Expiry hands all of them back for deletion.
        _ = undo.keep(files: [.init(fileURL: file, seconds: 31), .init(fileURL: second, seconds: 30)], at: t0, token: token)
        TestSupport.expectEqual(undo.discard(token: token)?.fileURLs, [file, second])
        TestSupport.expect(undo.keep(files: [], at: t0) == nil && undo.kept == nil, "Nothing to offer")
    }
}
