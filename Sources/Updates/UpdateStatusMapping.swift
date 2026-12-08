import Foundation

/// Turns the update helper's status file (`Updates/status.json`, written by
/// `JotUpdater`; see Updater/Core/UpdaterStatus.swift) into the one sentence
/// Settings shows. Pure, so the tests cover every case.
enum UpdateStatusMapping {
    /// nil means "show no status line": no report yet, or a build without an
    /// update source.
    static func status(from file: UpdaterStatus?, appVersion: String) -> JotUpdateStatus? {
        guard let file else { return nil }
        switch file.state {
        case .off:
            return nil
        case .development:
            return .development
        case .upToDate:
            return .upToDate
        case .ready, .installing:
            // A staged version that is not newer than the running app (it was
            // installed some other way) is nothing to restart for.
            guard let text = file.version, let staged = UpdaterVersion(text) else { return .couldNotCheck }
            if let running = UpdaterVersion(appVersion), !(staged > running) { return .upToDate }
            return .ready(version: text)
        case .needsManualUpdate:
            return .manualUpdate
        case .failed:
            // After a rollback the helper keeps reporting the failed version
            // until a newer release appears.
            if let failed = file.failedVersion, file.version == failed {
                return .rolledBack(failed: failed, current: file.installedVersion ?? appVersion)
            }
            return .couldNotCheck
        }
    }

    /// The release page opened by "Releases Page", for the repository stamped
    /// into Info.plist (`JotUpdateRepository`). nil if the value is not a
    /// plain `owner/name`.
    static func releasePage(repository: String?) -> URL? {
        guard let repository, isRepository(repository) else { return nil }
        return URL(string: "https://github.com/\(repository)/releases/latest")
    }

    /// `owner/name` with letters, digits, `.`, `_` and `-` only (the helper
    /// checks the same value more strictly before it uses it).
    static func isRepository(_ text: String) -> Bool {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        return parts.allSatisfy { part in
            (1...100).contains(part.utf8.count) && part != "." && part != ".." && !part.hasPrefix("-")
                && part.utf8.allSatisfy { b in
                    (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
                        || b == 0x2E || b == 0x5F || b == 0x2D
                }
        }
    }
}
