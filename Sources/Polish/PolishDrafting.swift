import Foundation

/// The token bookkeeping behind Polish's speed, kept apart from llama.cpp so
/// it can be tested. Pure; the test runner compiles this file.
enum PolishDrafting {
    /// Prompt-lookup drafting. A rewrite is mostly a copy of what was said
    /// (about 92% of its words), so when the last few tokens the model wrote
    /// also occur in the transcript, the transcript's next tokens are a good
    /// guess at what comes next. The main model checks every guess, exactly
    /// as it checks the draft head's, so the text cannot change.
    struct Lookup: Equatable {
        /// Matched n-gram lengths, longest tried first. A single token is
        /// enough because a match is only used when the draft head agrees.
        var longest = 3
        var shortest = 1
        /// Tokens proposed per match. More made no measurable difference to
        /// tokens per pass, and a pass of more than 14 tokens changed one
        /// reply of 200 (another GPU kernel, other rounding).
        var count = 12
    }

    /// Tokens of `source` that followed the last `n` tokens of `history`
    /// there (n from `lookup.longest` down to `lookup.shortest`), at most
    /// `limit` of them, and where they end in `source`. Of several matches,
    /// the one that continues from `cursor` (where the last copied span
    /// ended) is preferred, then the next one after it, then the last one
    /// before it, so a repeated phrase is followed in order.
    static func proposal(history: [Int32], source: [Int32], cursor: Int, lookup: Lookup, limit: Int) -> (tokens: [Int32], end: Int)? {
        guard limit > 0, lookup.shortest >= 1, !source.isEmpty else { return nil }
        for n in stride(from: lookup.longest, through: lookup.shortest, by: -1) where history.count >= n && source.count > n {
            let key = Array(history.suffix(n))
            var best: Int?
            var start = 0
            while start + n < source.count {
                if source[start] == key[0], Array(source[start..<start + n]) == key {
                    if let current = best {
                        let candidateAfter = start + n >= cursor, currentAfter = current + n >= cursor
                        // After the cursor: the earliest wins. Before it: the latest.
                        if candidateAfter && (!currentAfter || start < current) || !candidateAfter && !currentAfter && start > current {
                            best = start
                        }
                    } else {
                        best = start
                    }
                }
                start += 1
            }
            guard let match = best else { continue }
            let from = match + n
            let to = min(source.count, from + min(limit, lookup.count))
            if from < to { return (Array(source[from..<to]), to) }
        }
        return nil
    }

    /// How many leading tokens two sequences share: what of a request the
    /// context already holds from the one before (or from the part prepared
    /// while the user spoke).
    static func commonPrefix(_ a: [Int32], _ b: [Int32]) -> Int {
        var count = 0
        let limit = min(a.count, b.count)
        while count < limit, a[count] == b[count] { count += 1 }
        return count
    }

    // MARK: - Will it make the deadline?

    /// Measured speeds of one model on this Mac, in tokens a millisecond:
    /// how fast it reads a request and how fast it writes a reply (drafts
    /// included). Zero until measured.
    struct Speed: Equatable {
        var prefill = 0.0
        var generate = 0.0

        /// Folds one measurement in (an average that follows the Mac's
        /// current state: other GPU work, thermal state).
        mutating func record(prefillTokens: Int, prefillMs: Double, replyTokens: Int, generateMs: Double) {
            if prefillTokens >= 16, prefillMs > 1 { prefill = Self.blend(prefill, Double(prefillTokens) / prefillMs) }
            if replyTokens >= 8, generateMs > 1 { generate = Self.blend(generate, Double(replyTokens) / generateMs) }
        }

        private static func blend(_ old: Double, _ new: Double) -> Double {
            old == 0 ? new : 0.7 * old + 0.3 * new
        }
    }

    /// A reply is about as long as what was said (most of it is a copy, and
    /// the fillers it drops make it shorter). For deciding to give up, the
    /// expected length is taken short on purpose, so a reply that could
    /// still make it is never abandoned.
    static let expectedReplyShare = 0.75

    /// Whether a piece of `transcriptTokens` tokens, `generated` of whose
    /// reply tokens are written, can no longer be done by the deadline:
    /// `prefillTokens` still to read and the expected rest of the reply
    /// still to write, at the measured speeds. With no measurement yet it
    /// never gives up.
    static func cannotFinish(
        transcriptTokens: Int,
        prefillTokens: Int = 0,
        generated: Int = 0,
        speed: Speed,
        remainingMs: Double
    ) -> Bool {
        guard speed.generate > 0 else { return false }
        let toWrite = max(0, Double(transcriptTokens) * expectedReplyShare - Double(generated))
        let toRead = speed.prefill > 0 ? Double(prefillTokens) / speed.prefill : 0
        return toRead + toWrite / speed.generate > remainingMs
    }
}
