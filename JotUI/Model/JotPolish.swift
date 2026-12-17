import Foundation
import Observation

/// How much Polish does. Off types exactly what the fixed rules produce.
enum JotPolishMode: String, CaseIterable, Identifiable {
    case off, on, max

    var id: Self { self }

    var title: String {
        switch self {
        case .off: return "Off"
        case .on: return "On"
        case .max: return "Max"
        }
    }
}

/// What the Polish model row says. Each case is a sentence that is true
/// whenever it is shown, with at most one button (as `JotUpdateStatus`).
enum JotPolishStatus: Equatable {
    /// The model is not on this Mac yet. `size` is already formatted ("4.7 GB").
    case needsDownload(size: String)
    /// `fraction` is 0...1; `done` and `total` are already formatted.
    case downloading(fraction: Double, done: String, total: String)
    /// The download finished and is being checked before use.
    case verifying
    /// `needed` is the free space the download requires, formatted.
    case notEnoughSpace(needed: String)
    case failed
    /// Max was chosen on a Mac with less than 32 GB of memory.
    case needsMoreMemory
    /// The model is on this Mac but would not load. Dictation is unaffected.
    case couldNotStart

    var message: String {
        switch self {
        case .needsDownload(let size): return "Download the model (\(size)) to use Polish."
        case let .downloading(fraction, done, total):
            return "Downloading the model\u{2026} \(Self.percent(fraction))% (\(done) of \(total))."
        case .verifying: return "Checking the download\u{2026}"
        case .notEnoughSpace(let needed): return "There isn\u{2019}t enough free space. The model needs \(needed) free."
        case .failed: return "Couldn\u{2019}t download the model."
        case .needsMoreMemory: return "Max needs a Mac with 32 GB of memory."
        case .couldNotStart: return "Polish couldn\u{2019}t start the model. Jott types the text as before."
        }
    }

    /// The download's progress, 0...1, while downloading; nil otherwise.
    var progress: Double? {
        if case .downloading(let fraction, _, _) = self { return Self.unit(fraction) }
        return nil
    }

    enum Action: Equatable {
        case download
        case cancel
        case retry
    }

    /// The one button the row shows next to the message, if any.
    var action: Action? {
        switch self {
        case .needsDownload: return .download
        case .downloading: return .cancel
        case .notEnoughSpace, .failed, .couldNotStart: return .retry
        case .verifying, .needsMoreMemory: return nil
        }
    }

    /// Whole percent, rounded down so it reads 100 only when complete.
    private static func percent(_ fraction: Double) -> Int {
        Int((unit(fraction) * 100).rounded(.down))
    }

    /// Clamped to 0...1 (this file stands alone, so tests can compile it).
    private static func unit(_ x: Double) -> Double { min(max(x, 0), 1) }
}

/// Polish: an optional language model, running on this Mac, that tidies the
/// text after the fixed rules. The app never touches the network: a helper
/// downloads the model, and this only reports its state and the user's choice.
@MainActor
protocol PolishProviding: AnyObject, Observable {
    var mode: JotPolishMode { get set }
    /// False on Macs with less than 32 GB of memory: Max is shown but cannot
    /// be chosen.
    var isMaxAvailable: Bool { get }
    /// nil when there is nothing to say (Polish is off, or the model is ready).
    var status: JotPolishStatus? { get }
    /// Starts the model download (status `.needsDownload`).
    func download()
    /// Stops a download in progress (status `.downloading`).
    func cancelDownload()
    /// Tries again after `.notEnoughSpace`, `.failed` or `.couldNotStart`.
    func retry()
    /// Reads one line typed to Jott in the island with the local model
    /// (`brief` is the task, given with the line in one turn), on this Mac.
    /// Never loads the model for it: says why there is no answer instead.
    /// `started` runs on the main thread when the model actually begins on
    /// it (after any wait for it to load); the deadline counts from there.
    func readLine(_ line: String, brief: String, started: @escaping @MainActor @Sendable () -> Void) async -> JotLineReading
    /// The model is loaded and ready to read a line now.
    var isReadyToRead: Bool { get }
    /// The island opened: process the part of every read that never changes
    /// (its task), so a read only adds its line.
    func prepareToRead(brief: String)
}

/// The model's raw answer to a typed line, or why there is none. The raw
/// text is untrusted; the island validates it (`IslandInstruction.validate`).
enum JotLineReading: Equatable {
    case reply(String)
    case polishOff
    case notDownloaded
    /// Downloaded but not loaded yet (just switched on, or freed for memory).
    case notReady
    case failed
}
