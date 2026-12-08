import Foundation

/// Per-stage timings of one dictation, for the run log and the system log.
/// Numbers only: never any transcript text.
struct DictationTimings: Equatable {
    var audioSeconds: Double
    /// Time spent speaking (`SpeechTime`); nil in rows written before it existed.
    var speechSeconds: Double?
    var modelWaitMs: Double
    var audioDecodeMs: Double
    var whisperMs: Double
    var rulesMs: Double
    var pasteMs: Double?
    /// What Polish did and how long it took, e.g. "polish 412 ms" or
    /// "polish fell back (negation added) 380 ms" (`PolishStep.summary`);
    /// nil when Polish is off or has no model.
    var polish: String?
    /// Which kind of app and style were applied, e.g. "personal casual".
    var style: String?
    /// The stock-phrase filter dropped Whisper's text (see `StockHallucinationFilter`).
    var droppedStockPhrase = false

    init(
        audioSeconds: Double,
        modelWaitMs: Double,
        audioDecodeMs: Double,
        whisperMs: Double,
        rulesMs: Double,
        pasteMs: Double? = nil,
        style: String? = nil
    ) {
        self.audioSeconds = audioSeconds
        self.modelWaitMs = modelWaitMs
        self.audioDecodeMs = audioDecodeMs
        self.whisperMs = whisperMs
        self.rulesMs = rulesMs
        self.pasteMs = pasteMs
        self.style = style
    }

    /// One line, e.g. "audio 4.84 s · model wait 0 ms · decode 2 ms · whisper 334 ms · rules 0.4 ms · polish 412 ms · style personal casual · paste 35 ms".
    /// The run log stores this line, and the recording's length is read back
    /// from it (`audioSeconds(inSummary:)`), so the length keeps two decimals.
    var summary: String {
        var parts = [String(format: "audio %.2f s", audioSeconds)]
        if let speechSeconds {
            parts.append(String(format: "speech %.2f s", speechSeconds))
        }
        parts += [
            "model wait \(Self.format(modelWaitMs))",
            "decode \(Self.format(audioDecodeMs))",
            "whisper \(Self.format(whisperMs))",
            "rules \(Self.format(rulesMs))",
        ]
        if let polish {
            parts.append(polish)
        }
        if let style {
            parts.append("style \(style)")
        }
        if droppedStockPhrase {
            parts.append("stock-phrase filter fired")
        }
        if let pasteMs {
            parts.append("paste \(Self.format(pasteMs))")
        }
        return parts.joined(separator: " · ")
    }

    /// The recording's length from a stored `summary` line ("audio 4.84 s · ...";
    /// rows written before two decimals have one). Nil for an empty line, and
    /// for anything else that does not start that way.
    static func audioSeconds(inSummary summary: String) -> Double? {
        let prefix = "audio "
        guard summary.hasPrefix(prefix) else { return nil }
        let rest = summary.dropFirst(prefix.count)
        guard let unitRange = rest.range(of: " s") else { return nil }
        let afterUnit = rest[unitRange.upperBound...]
        guard afterUnit.isEmpty || afterUnit.hasPrefix(" ·") else { return nil }
        let number = rest[..<unitRange.lowerBound]
        guard !number.isEmpty, number.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }),
              let seconds = Double(number), seconds.isFinite, seconds >= 0 else { return nil }
        return seconds
    }

    /// The time spent speaking from a stored `summary` line (" · speech 2.10 s · "),
    /// nil when the line has none.
    static func speechSeconds(inSummary summary: String) -> Double? {
        for part in summary.components(separatedBy: " · ") where part.hasPrefix("speech ") && part.hasSuffix(" s") {
            let number = part.dropFirst("speech ".count).dropLast(2)
            guard !number.isEmpty, number.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }),
                  let seconds = Double(number), seconds.isFinite, seconds >= 0 else { return nil }
            return seconds
        }
        return nil
    }

    static func milliseconds(since start: DispatchTime) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
    }

    /// Whole milliseconds from 10 ms up, one decimal below that.
    static func format(_ milliseconds: Double) -> String {
        let value = max(0, milliseconds)
        return value >= 10 ? String(format: "%.0f ms", value) : String(format: "%.1f ms", value)
    }
}

// The small types below are kept here (rather than in AppState) so the test
// runner, which cannot import AppKit state, can check them.

/// The dictations still being transcribed. A dictation gets a new ID when
/// recording stops, and a new dictation may be recorded while earlier ones
/// are still transcribing, so several can be in flight; the speech engine
/// runs them one at a time in the order they stopped, so they are typed in
/// that order. Esc abandons all of them. Anything a dictation finishes later
/// (its result, its error, its cancellation) only counts while it is still
/// in flight, so a cancelled dictation can never paste over another.
struct DictationOwnership: Equatable {
    private(set) var inFlight: [UInt64] = []
    private var lastIssued: UInt64 = 0

    /// The most recent dictation still in flight.
    var current: UInt64? { inFlight.last }
    var isEmpty: Bool { inFlight.isEmpty }

    /// Starts a new dictation.
    mutating func begin() -> UInt64 {
        lastIssued &+= 1
        inFlight.append(lastIssued)
        return lastIssued
    }

    func owns(_ id: UInt64) -> Bool {
        inFlight.contains(id)
    }

    /// Ends `id` if it is still in flight; returns whether it was.
    @discardableResult
    mutating func finish(_ id: UInt64) -> Bool {
        guard let index = inFlight.firstIndex(of: id) else { return false }
        inFlight.remove(at: index)
        return true
    }

    /// Cancel: nothing in flight any more.
    mutating func abandon() {
        inFlight.removeAll()
    }
}

/// The app a dictation was typed into: the frontmost app when recording
/// stopped, by name and bundle identifier only (what
/// `NSWorkspace.frontmostApplication` reports without any permission). What
/// is on screen there is read separately, for one dictation only
/// (`ScreenContextReader`), and never stored with it.
struct DictationTargetApp: Equatable {
    let name: String?
    let bundleIdentifier: String?

    /// Nil when the frontmost app is this app itself (by process, or by bundle
    /// identifier), or when nothing identifies it. Empty strings count as missing.
    static func resolve(
        name: String?,
        bundleIdentifier: String?,
        processIdentifier: Int32,
        ownProcessIdentifier: Int32,
        ownBundleIdentifier: String?
    ) -> DictationTargetApp? {
        guard processIdentifier != ownProcessIdentifier else { return nil }
        let name = name.flatMap { $0.isEmpty ? nil : $0 }
        let bundleIdentifier = bundleIdentifier.flatMap { $0.isEmpty ? nil : $0 }
        if let bundleIdentifier, let ownBundleIdentifier, bundleIdentifier == ownBundleIdentifier {
            return nil
        }
        guard name != nil || bundleIdentifier != nil else { return nil }
        return DictationTargetApp(name: name, bundleIdentifier: bundleIdentifier)
    }
}

/// Whether a synthetic ⌘V can reach the frontmost app, and whether it is
/// the right app. Without Accessibility trust the key events are dropped
/// silently; while secure input is on (a password field, or an app such as a
/// terminal that turned it on) macOS ignores them. And a dictation is typed
/// only into the app the user finished speaking in (`targetProcess`, the
/// frontmost app when recording stopped): with results waiting in line a slow
/// one could otherwise land in another app mid-typing, and a spoken "press
/// enter" would press Return there. In every one of these cases the text goes
/// to the clipboard instead, with "Copied. Press ⌘V to paste."
enum PasteDelivery: Equatable {
    case paste
    case clipboardOnly(Reason)

    enum Reason: Equatable {
        case noAccessibility
        case secureInput
        /// Another app is in front now than the one the dictation was for.
        case targetChanged
    }

    static let clipboardOnlyNotice = "Copied. Press ⌘V to paste."

    /// `targetProcess` nil: no particular app (nothing was in front when
    /// recording stopped), so whatever is in front now gets it.
    static func decide(
        accessibilityTrusted: Bool,
        secureInputEnabled: Bool,
        targetProcess: Int32? = nil,
        frontmostProcess: Int32? = nil
    ) -> PasteDelivery {
        if !accessibilityTrusted { return .clipboardOnly(.noAccessibility) }
        if let targetProcess, targetProcess != frontmostProcess { return .clipboardOnly(.targetChanged) }
        if secureInputEnabled { return .clipboardOnly(.secureInput) }
        return .paste
    }
}
