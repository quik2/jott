import Foundation

/// Where `JotUpdater fetch-model` downloads Polish's model files from.
///
/// Only the helper compiles this file (it is not in `UPDATER_APP_SOURCES`),
/// so the app binary contains no model host name; `Tools/verify-privacy.sh`
/// checks the app with `strings`.
///
/// Each file is fetched from Hugging Face at a pinned commit:
/// `https://huggingface.co/<repository>/resolve/<revision>/<file>`. A pinned
/// revision never changes, and the catalog's size and SHA-256 are checked
/// before a file is used, so a different file can never be installed.
enum PolishModelHosts {
    /// Serves `/<repository>/resolve/<revision>/<file>` and answers with a
    /// 302 to its storage.
    static let resolve = "huggingface.co"
    /// The 302 target for these files, observed on 2026-12-07
    /// (`/xet-bridge-us/...`): Hugging Face's CDN in front of Xet storage.
    static let xetCDN = "us.aws.cdn.hf.co"
    /// Hugging Face's Xet storage bridge, the documented host behind that CDN.
    static let xetBridge = "cas-bridge.xethub.hf.co"
    /// Hugging Face's LFS CDN hosts, for other regions and for files not yet
    /// on Xet.
    static let lfsCDN = "cdn-lfs.hf.co"
    static let lfsCDNUS = "cdn-lfs-us-1.hf.co"
    static let lfsCDNEU = "cdn-lfs-eu-1.hf.co"

    /// The only hosts a model download may touch, the first request or any
    /// redirect. Separate from `UpdaterHosts.releaseHosts`: release downloads
    /// stay GitHub-only and model downloads Hugging Face-only. HTTPS only,
    /// exact match, no wildcards, at most `UpdaterLimits.redirects` redirects.
    static let modelHosts: Set<String> = [resolve, xetCDN, xetBridge, lfsCDN, lfsCDNUS, lfsCDNEU]

    static let base = "https://" + resolve
}

extension UpdaterURLPolicy {
    static let models = UpdaterURLPolicy(allowedHosts: PolishModelHosts.modelHosts)
}

/// A model's repository and the commit its files are pinned to.
struct PolishModelSource: Equatable {
    let repository: String
    let revision: String
}

enum PolishModelSources {
    static let sources: [String: PolishModelSource] = [
        PolishModelCatalog.standard.name: PolishModelSource(
            repository: "ggml-org/gemma-4-E4B-it-GGUF",
            revision: "8903cb408c7df39cde2ed15fac397e6d7be92951"),
        PolishModelCatalog.large.name: PolishModelSource(
            repository: "ggml-org/gemma-4-12B-it-GGUF",
            revision: "501d13dba70e3c02b1b12c78fd9e6b08ad413960"),
    ]

    /// `<base>/<repository>/resolve/<revision>/<file>`, or nil if any part is
    /// not what it should be (a repository slug, a 40-digit lowercase commit,
    /// a safe file name).
    static func url(base: URL, source: PolishModelSource, file: String) -> URL? {
        guard UpdaterNames.isRepositorySlug(source.repository), isRevision(source.revision),
              UpdaterNames.isSafeFileName(file) else { return nil }
        return URL(string: base.absoluteString + "/" + source.repository + "/resolve/" + source.revision + "/" + file)
    }

    /// A full git commit: 40 lowercase hexadecimal digits.
    static func isRevision(_ text: String) -> Bool {
        text.utf8.count == 40 && text.utf8.allSatisfy {
            ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9")) || ($0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "f"))
        }
    }
}
