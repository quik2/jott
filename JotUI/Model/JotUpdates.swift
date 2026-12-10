import Foundation
import Observation

/// What the Updates row says. Each case is a sentence that is true whenever
/// it is shown; the app maps the update helper's status file onto these
/// (Sources/JotBridge/JotBridgeCore.swift, `JotUpdateMapping`).
enum JotUpdateStatus: Equatable {
    case upToDate
    /// A verified update is staged; restarting installs it.
    case ready(version: String)
    case development
    case couldNotCheck
    /// A newer version exists, but the app is somewhere it cannot replace
    /// itself (not writable, a read-only disk, or run from a temporary copy).
    case manualUpdate
    /// The last update did not start and was rolled back. Shown until a
    /// newer release appears.
    case rolledBack(failed: String, current: String)

    var message: String {
        switch self {
        case .upToDate: return "Jott is up to date."
        case .ready(let version): return "Version \(version) is ready. Restart to update."
        case .development: return "Updates are off for development builds."
        case .couldNotCheck: return "Couldn\u{2019}t check for updates."
        case .manualUpdate: return "Jott can\u{2019}t update itself here. Download the new version from the releases page."
        case let .rolledBack(failed, current): return "Version \(failed) didn\u{2019}t start, so Jott stayed on \(current)."
        }
    }

    enum Action: Equatable {
        case restart
        case openReleasePage
    }

    /// The one button the row shows next to the message, if any.
    var action: Action? {
        switch self {
        case .ready: return .restart
        case .manualUpdate: return .openReleasePage
        default: return nil
        }
    }
}

/// Automatic updates. The app never touches the network: a helper inside it
/// checks and installs, and this only reports the helper's status and the
/// user's switch.
@MainActor
protocol UpdatesProviding: AnyObject, Observable {
    /// False in builds without an update source; then no row is shown at all.
    var isAvailable: Bool { get }
    /// "Keep Jott up to date". Stored under `automatic_updates` (default on).
    var automaticUpdates: Bool { get set }
    /// nil until the helper has reported once, and while updates are switched off.
    var status: JotUpdateStatus? { get }
    /// Quits and installs the staged update, once no dictation is in progress.
    func restartToUpdate()
    /// Opens the release page in the browser.
    func openReleasePage()
    /// True while the helper is checking (after "Check Now" or the daily check).
    var isChecking: Bool { get }
    /// "Check Now": asks the helper to check at once (only while
    /// `automaticUpdates` is on).
    func checkNow()
}
