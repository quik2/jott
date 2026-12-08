import Foundation

/// `~/Library/Application Support/<App>/Updates/status.json`, written by the
/// helper after every run. The app reads it to show one line in Settings; it
/// never needs the network to do so.
///
/// ```json
/// { "checkedAt": "2026-12-07T10:00:00Z", "installedVersion": "1.2.3",
///   "state": "ready", "version": "1.3.0" }
/// ```
struct UpdaterStatus: Equatable {
    enum State: String, CaseIterable {
        /// The build has no update source (every ordinary `make` build).
        case off
        /// The app is not signed with a Developer ID, so updates are off.
        case development
        /// The installed version is the latest release.
        case upToDate = "up-to-date"
        /// A verified update for `version` is staged and can be installed.
        case ready
        /// `install` is replacing the app.
        case installing
        /// `version` is available, but the helper cannot replace the app
        /// where it is (not writable, a read-only volume, or translocated).
        case needsManualUpdate = "needs-manual-update"
        /// The last check or install failed; `lastError` says why.
        case failed = "error"
    }

    var state: State
    /// The available, staged or just-installed version, depending on `state`.
    var version: String?
    var installedVersion: String?
    var checkedAt: Date
    var lastError: String?
    /// A version that was installed, did not start and was rolled back. The
    /// helper does not stage it again.
    var failedVersion: String?

    func encoded() -> Data {
        var root: [String: Any] = [
            "state": state.rawValue,
            "checkedAt": Self.formatter.string(from: checkedAt),
        ]
        if let version { root["version"] = version }
        if let installedVersion { root["installedVersion"] = installedVersion }
        if let lastError { root["lastError"] = lastError }
        if let failedVersion { root["failedVersion"] = failedVersion }
        // Strings only.
        let data = try! JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .prettyPrinted])
        return data + Data("\n".utf8)
    }

    /// Reads a status file. Unknown keys are ignored; a file that is missing
    /// a state or a date, or is too large, gives nil. Versions that do not
    /// parse are dropped, and error text is cut to 300 characters.
    static func decode(_ data: Data) -> UpdaterStatus? {
        guard data.count <= 16 << 10,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stateText = root["state"] as? String, let state = State(rawValue: stateText),
              let dateText = root["checkedAt"] as? String, let date = formatter.date(from: dateText) else { return nil }
        func version(_ key: String) -> String? {
            guard let text = root[key] as? String, UpdaterVersion(text) != nil else { return nil }
            return text
        }
        let error = (root["lastError"] as? String).map { String($0.prefix(300)) }
        return UpdaterStatus(state: state, version: version("version"), installedVersion: version("installedVersion"),
                             checkedAt: date, lastError: error, failedVersion: version("failedVersion"))
    }

    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}
