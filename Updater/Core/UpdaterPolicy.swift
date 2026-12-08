import Foundation

/// Size limits and timeouts for everything the helper reads from the network
/// or waits for. A download larger than its limit is cancelled while it runs.
enum UpdaterLimits {
    static let fileNameLength = 128
    static let releaseJSONBytes: Int64 = 1 << 20          // 1 MiB; a release with a few assets is ~10 KiB
    static let manifestBytes: Int64 = 64 << 10            // 64 KiB
    static let updateZipBytes: Int64 = 256 << 20          // 256 MiB; the app without models is ~15 MB
    static let fullZipBytes: Int64 = 3 << 30              // 3 GiB; the app with its models is ~800 MB
    static let modelBytes: Int64 = 4 << 30                // one model file
    static let assets = 100
    static let models = 16
    static let zipEntries = 20_000
    static let redirects = 5

    /// No byte for this long fails a request.
    static let idleTimeout: TimeInterval = 30
    /// Whole-transfer limits.
    static let metadataTimeout: TimeInterval = 60
    static let updateZipTimeout: TimeInterval = 30 * 60
    static let fullZipTimeout: TimeInterval = 3 * 60 * 60
    /// One Polish model file (`fetch-model`): ~7.2 GB must fit on a slow line.
    static let modelFileTimeout: TimeInterval = 6 * 60 * 60

    /// How long `install` waits for the running app to quit.
    static let appExitTimeout: TimeInterval = 120
    /// How long `install` waits for a `check` already running to finish.
    static let lockWait: TimeInterval = 10 * 60
    /// How long `install` waits for the new version to say it launched.
    static let launchTimeout: TimeInterval = 20
}

/// The only hosts the helper talks to for updates. (`fetch-model` talks only
/// to its own list, `PolishModelHosts`.)
///
/// - `api.github.com` answers `GET /repos/<owner>/<name>/releases/latest`.
/// - `github.com` serves `/<owner>/<name>/releases/download/<tag>/<asset>`,
///   which redirects to a storage host.
/// - The storage hosts are the ones GitHub documents for release downloads
///   (the domains to allow for GitHub-hosted downloads and self-hosted runners
///   in GitHub's documentation): `release-assets.githubusercontent.com`
///   (current) and `objects.githubusercontent.com` (older).
///
/// Every host must match exactly; there are no wildcards. A redirect to any
/// other host is refused and the check fails.
enum UpdaterHosts {
    static let releaseHosts: Set<String> = [
        "api.github.com",
        "github.com",
        "release-assets.githubusercontent.com",
        "objects.githubusercontent.com",
    ]
    static let apiBase = "https://api.github.com"
    static let downloadBase = "https://github.com"
}

/// Decides whether a URL (the first one or a redirect target) may be fetched.
struct UpdaterURLPolicy: Equatable {
    var allowedHosts: Set<String>
    /// Hosts that may be fetched over plain HTTP, on any port. Empty in every
    /// build except the testing build, which talks only to a local server.
    var plainHTTPHosts: Set<String> = []

    static let release = UpdaterURLPolicy(allowedHosts: UpdaterHosts.releaseHosts)

    func permits(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              url.user == nil, url.password == nil,
              allowedHosts.contains(host) else { return false }
        switch scheme {
        case "https": return url.port == nil || url.port == 443
        case "http": return plainHTTPHosts.contains(host)
        default: return false
        }
    }
}

/// Checks on every name and string the helper reads from the network.
enum UpdaterNames {
    private static func ascii(_ s: String, _ allowed: (UInt8) -> Bool) -> Bool {
        s.utf8.allSatisfy(allowed)
    }

    private static func isNameByte(_ b: UInt8) -> Bool {
        (b >= UInt8(ascii: "a") && b <= UInt8(ascii: "z"))
            || (b >= UInt8(ascii: "A") && b <= UInt8(ascii: "Z"))
            || (b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9"))
            || b == UInt8(ascii: ".") || b == UInt8(ascii: "_") || b == UInt8(ascii: "-")
    }

    /// A single file name: letters, digits, `.`, `_` and `-`, at most 128
    /// bytes, not starting with `.` or `-`, and never `..`. No path separators.
    static func isSafeFileName(_ name: String) -> Bool {
        guard (1...UpdaterLimits.fileNameLength).contains(name.utf8.count),
              ascii(name, isNameByte),
              !name.hasPrefix("."), !name.hasPrefix("-"),
              !name.contains("..") else { return false }
        return true
    }

    /// 64 lowercase hexadecimal digits.
    static func isSHA256(_ text: String) -> Bool {
        text.utf8.count == 64 && ascii(text) {
            ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9")) || ($0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "f"))
        }
    }

    /// `owner/name` as GitHub allows them: an owner of 1 to 39 letters,
    /// digits and hyphens, not starting with a hyphen; a repository name of 1
    /// to 100 letters, digits, `.`, `_` and `-`, not `.` or `..`.
    static func isRepositorySlug(_ slug: String) -> Bool {
        let pieces = slug.split(separator: "/", omittingEmptySubsequences: false)
        guard pieces.count == 2 else { return false }
        let owner = String(pieces[0]), repo = String(pieces[1])
        let ownerOK = (1...39).contains(owner.utf8.count) && !owner.hasPrefix("-") && ascii(owner) {
            ($0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z")) || ($0 >= UInt8(ascii: "A") && $0 <= UInt8(ascii: "Z"))
                || ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9")) || $0 == UInt8(ascii: "-")
        }
        let repoOK = (1...100).contains(repo.utf8.count) && repo != "." && repo != ".." && ascii(repo, isNameByte)
        return ownerOK && repoOK
    }

    /// The files a release publishes for updates (the disk image is for new
    /// users and never downloaded by the helper).
    static func manifestName(app: String, version: UpdaterVersion) -> String { "\(app)-\(version.text).update.json" }
    static func updateZipName(app: String, version: UpdaterVersion) -> String { "\(app)-\(version.text).update.zip" }
    static func fullZipName(app: String, version: UpdaterVersion) -> String { "\(app)-\(version.text).full.zip" }
}

/// The URLs the helper builds. Every part is checked before it is used, and
/// the download URL is built from the repository, tag and asset name rather
/// than taken from the API response.
enum UpdaterURLs {
    static func latestRelease(apiBase: URL, repository: String) -> URL? {
        guard UpdaterNames.isRepositorySlug(repository) else { return nil }
        return URL(string: apiBase.absoluteString + "/repos/" + repository + "/releases/latest")
    }

    static func asset(downloadBase: URL, repository: String, version: UpdaterVersion, name: String) -> URL? {
        guard UpdaterNames.isRepositorySlug(repository), UpdaterNames.isSafeFileName(name) else { return nil }
        return URL(string: downloadBase.absoluteString + "/" + repository + "/releases/download/" + version.tag + "/" + name)
    }
}
