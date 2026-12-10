import Foundation

/// The app was called Jot before it was Jott. Everything it keeps lives in
/// `Application Support/<app name>` (history, audio, the learned texting
/// style, Polish's downloaded models, updates), so the first launch under the
/// new name moves `Application Support/Jot` to `Application Support/Jott`
/// before anything opens either. A rename on the same volume: instant,
/// nothing copied, the multi-GB models included. Settings (UserDefaults) and
/// permissions follow the bundle identifier, which did not change. The test
/// runner compiles this file.
enum AppDataMigration {
    /// The folder name of the copy before the rename, for a copy named `name`;
    /// nil when there is nothing to move from (any other name, so test,
    /// preview and differently named builds never touch Jot's data).
    static func previousFolderName(for name: String) -> String? {
        name == "Jott" ? "Jot" : nil
    }

    enum Outcome: Equatable {
        /// The old folder is now the new one.
        case moved
        /// No old folder: a new install, or moved on an earlier launch.
        case nothingToMove
        /// Both exist (this copy already made its own folder, or an older copy
        /// still running made a new old one). Neither is touched: merging
        /// two histories or model folders is not worth the risk.
        case bothExist
        /// The move failed (for example a permission problem); both stay as
        /// they were and the next launch tries again.
        case failed
    }

    /// Renames `base/old` to `base/new` when the first exists and the second
    /// does not. Never overwrites, never copies, never deletes.
    static func moveFolder(in base: URL, from old: String, to new: String,
                           fileManager: FileManager = .default) -> Outcome {
        let source = base.appendingPathComponent(old, isDirectory: true)
        let destination = base.appendingPathComponent(new, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .nothingToMove
        }
        // fileExists follows a symlink; a dangling one still occupies the name.
        if fileManager.fileExists(atPath: destination.path)
            || (try? fileManager.destinationOfSymbolicLink(atPath: destination.path)) != nil {
            return .bothExist
        }
        do {
            try fileManager.moveItem(at: source, to: destination)
            return .moved
        } catch {
            return .failed
        }
    }

    /// The launch step: `Application Support/Jot` to the running app's own
    /// folder name, when this copy is Jott. Call it before anything reads or
    /// creates the app's folder.
    static func atLaunch(appName: String = AppName.displayName,
                         fileManager: FileManager = .default) -> Outcome {
        guard let old = previousFolderName(for: appName),
              let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return .nothingToMove
        }
        return moveFolder(in: support, from: old, to: appName, fileManager: fileManager)
    }
}
