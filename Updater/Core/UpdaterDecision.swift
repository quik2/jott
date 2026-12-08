import Foundation

/// Whether the latest release is worth downloading at all.
enum UpdaterAvailability: Equatable {
    case upToDate
    /// The latest release was installed before, did not start and was rolled back.
    case skippedFailed
    case available

    static func of(latest: UpdaterVersion, installed: UpdaterVersion, failedVersion: String?) -> UpdaterAvailability {
        guard latest > installed else { return .upToDate }
        if let failedVersion, let failed = UpdaterVersion(failedVersion), failed == latest { return .skippedFailed }
        return .available
    }
}

/// Everything the helper found out about the installed app and a staged
/// candidate. Collected by the helper (signature checks, `spctl`, the two
/// Info.plist files); judged by `UpdaterDecision.decide`.
struct UpdaterFacts: Equatable {
    /// The installed app satisfies the trust requirement: a Developer ID
    /// signature in every build that ships.
    var installedIsTrusted: Bool
    var installedBundleID: String
    var installedVersion: UpdaterVersion
    /// The version named by the release tag and the update description.
    var releaseVersion: UpdaterVersion
    var candidateBundleID: String?
    /// `CFBundleShortVersionString` from the candidate's own (signed) Info.plist.
    var candidateVersion: UpdaterVersion?
    var candidateMinimumSystem: UpdaterVersion?
    var currentSystem: UpdaterVersion
    /// nil when the strict, deep, all-architectures check passed; otherwise why not.
    var signatureProblem: String?
    /// The candidate satisfies the installed app's designated requirement.
    var satisfiesInstalledRequirement: Bool
    /// Gatekeeper accepts the candidate as notarized (or the check is not
    /// required, which only the testing build allows).
    var gatekeeperAccepts: Bool
}

enum UpdaterRefusal: Equatable, CustomStringConvertible {
    case developmentBuild
    case bundleIdentifier(expected: String, found: String?)
    case signature(String)
    case differentDeveloper
    case notNotarized
    case versionMismatch(release: String, candidate: String?)
    case notNewer(candidate: String, installed: String)
    case needsNewerSystem(String)

    var description: String {
        switch self {
        case .developmentBuild:
            return "Updates are off for development builds."
        case let .bundleIdentifier(expected, found):
            return "The update's bundle identifier is \(found ?? "missing"), not \(expected)."
        case let .signature(detail):
            return "The update's signature is not valid: \(detail)"
        case .differentDeveloper:
            return "The update is not signed by the same developer as the installed app."
        case .notNotarized:
            return "Gatekeeper does not accept the update as notarized."
        case let .versionMismatch(release, candidate):
            return "The release is \(release), but the app inside is \(candidate ?? "unversioned")."
        case let .notNewer(candidate, installed):
            return "The update (\(candidate)) is not newer than the installed version (\(installed))."
        case let .needsNewerSystem(minimum):
            return "The update needs macOS \(minimum) or later."
        }
    }
}

enum UpdaterVerdict: Equatable {
    case install
    case refuse(UpdaterRefusal)
}

/// The checks a candidate must pass before it is staged, and again before it
/// replaces the installed app. All must pass; the first failure is reported.
enum UpdaterDecision {
    static func decide(_ facts: UpdaterFacts) -> UpdaterVerdict {
        // 4. Only a Developer ID build updates itself.
        guard facts.installedIsTrusted else { return .refuse(.developmentBuild) }
        // 1. Same bundle identifier.
        guard let candidateID = facts.candidateBundleID, candidateID == facts.installedBundleID else {
            return .refuse(.bundleIdentifier(expected: facts.installedBundleID, found: facts.candidateBundleID))
        }
        // 2. A valid signature over every file, nested code and architecture.
        if let problem = facts.signatureProblem { return .refuse(.signature(problem)) }
        // 3. The installed app's designated requirement: same identifier, same team.
        guard facts.satisfiesInstalledRequirement else { return .refuse(.differentDeveloper) }
        // 5. Notarized.
        guard facts.gatekeeperAccepts else { return .refuse(.notNotarized) }
        // 6. The app inside is the release it claims to be, and is newer.
        guard let candidateVersion = facts.candidateVersion,
              candidateVersion == facts.releaseVersion,
              candidateVersion.text == facts.releaseVersion.text else {
            return .refuse(.versionMismatch(release: facts.releaseVersion.text, candidate: facts.candidateVersion?.text))
        }
        guard candidateVersion > facts.installedVersion else {
            return .refuse(.notNewer(candidate: candidateVersion.text, installed: facts.installedVersion.text))
        }
        if let minimum = facts.candidateMinimumSystem, facts.currentSystem < minimum {
            return .refuse(.needsNewerSystem(minimum.text))
        }
        return .install
    }
}

/// Checks the entry list of an update zip before it is unpacked, using the
/// output of `zipinfo -1` (one name per line) and of plain `zipinfo` (an
/// `ls -l`-style line per entry, which shows symbolic links).
enum UpdaterZipListing {
    /// nil when every entry is inside `<appFolder>/` and the folder itself
    /// is present; otherwise the reason it is refused.
    static func problem(names: [String], appFolder: String) -> String? {
        guard !names.isEmpty else { return "The update zip is empty." }
        guard names.count <= UpdaterLimits.zipEntries else { return "The update zip has too many entries." }
        var sawFolder = false
        for name in names {
            if name.hasPrefix("/") || name.contains("\\") || name.utf8.contains(0) {
                return "The update zip has an entry with an unsafe path."
            }
            let components = name.split(separator: "/", omittingEmptySubsequences: false)
            if components.contains(where: { $0 == ".." || $0 == "." }) {
                return "The update zip has an entry with an unsafe path."
            }
            guard components.first.map(String.init) == appFolder else {
                return "The update zip holds something other than \(appFolder)."
            }
            if components.count == 1 || (components.count == 2 && components[1].isEmpty) { sawFolder = true }
            if components.dropFirst().dropLast().contains(where: { $0.isEmpty }) {
                return "The update zip has an entry with an unsafe path."
            }
        }
        return sawFolder ? nil : "The update zip does not contain \(appFolder)."
    }

    /// True if any entry in a long `zipinfo` listing is a symbolic link.
    static func containsSymbolicLink(longListing: String) -> Bool {
        longListing.split(separator: "\n").contains { $0.hasPrefix("l") }
    }
}
