import Foundation

/// Where the learned style lives: one versioned JSON file in
/// `~/Library/Application Support/Jott/Style/`, a folder only the user can
/// open (0700; the file 0600). "Forget my style" deletes the folder. The
/// test runner compiles this file.
struct PersonalStyleStore: Sendable {
    let directory: URL

    /// Bumped when the format changes. A file of another version reads as
    /// no style (the user learns again); it is never half-read.
    static let version = 1
    static let fileName = "style.json"

    var fileURL: URL { directory.appendingPathComponent(Self.fileName) }

    /// `Application Support/<app name>/Style`, beside the history.
    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent(AppName.displayName, isDirectory: true)
            .appendingPathComponent("Style", isDirectory: true)
    }

    private struct Stored: Codable {
        var version: Int
        var profile: PersonalStyleProfile
    }

    /// Only the version, so a newer file is recognised without decoding the rest.
    private struct Header: Codable { var version: Int }

    /// The saved style, or nil when there is none, it cannot be read, or it
    /// was written in another version.
    func load() -> PersonalStyleProfile? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let header = try? decoder.decode(Header.self, from: data), header.version == Self.version,
              let stored = try? decoder.decode(Stored.self, from: data) else { return nil }
        return stored.profile
    }

    func save(_ profile: PersonalStyleProfile) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        // Tighten a folder that already existed with looser permissions.
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Stored(version: Self.version, profile: profile))
        try data.write(to: fileURL, options: [.atomic])
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    /// Deletes the folder and everything in it. No folder is not an error.
    func forget() throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.removeItem(at: directory)
    }
}
