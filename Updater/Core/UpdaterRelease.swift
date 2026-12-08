import Foundation

/// An error with a message that is safe to show and to write to the status
/// file. Messages never contain data read from the network beyond names and
/// versions that already passed `UpdaterNames` or `UpdaterVersion`.
struct UpdaterError: Error, Equatable, CustomStringConvertible {
    /// What kind of failure it was, for `fetch-model`'s status file
    /// (`PolishModelStatus.Reason`). Everything else only shows the message.
    enum Kind: Equatable {
        case general
        /// The connection failed, timed out or was interrupted.
        case network
        /// The server answered something the helper does not accept: a status
        /// other than the expected one, a wrong range, too many bytes, or a
        /// redirect off the allowlist.
        case server
        /// The disk is full.
        case noSpace
        /// A downloaded file is not the expected size or SHA-256.
        case checksumMismatch
    }

    let message: String
    let kind: Kind
    init(_ message: String, kind: Kind = .general) {
        self.message = message
        self.kind = kind
    }
    var description: String { message }
}

/// One file attached to a GitHub release.
struct UpdaterAsset: Equatable {
    let name: String
    let size: Int64
}

/// The parts of GitHub's "latest release" answer the helper uses.
struct UpdaterRelease: Equatable {
    let version: UpdaterVersion
    let assets: [UpdaterAsset]

    /// Parses `GET /repos/<owner>/<name>/releases/latest`. Only `tag_name`,
    /// `draft`, `prerelease` and each asset's `name`, `size` and `state` are
    /// read; everything else is ignored. Assets with names that fail
    /// `UpdaterNames.isSafeFileName` are dropped, not trusted.
    static func parse(_ data: Data) throws -> UpdaterRelease {
        guard Int64(data.count) <= UpdaterLimits.releaseJSONBytes,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw UpdaterError("The release information is not valid JSON.")
        }
        guard let tag = root["tag_name"] as? String, let version = UpdaterVersion(tag: tag) else {
            throw UpdaterError("The latest release has no tag of the form v1.2.3.")
        }
        if root["draft"] != nil, !isFalse(root["draft"]) {
            throw UpdaterError("The latest release is a draft.")
        }
        if root["prerelease"] != nil, !isFalse(root["prerelease"]) {
            throw UpdaterError("The latest release is a pre-release.")
        }
        guard let list = root["assets"] as? [Any], list.count <= UpdaterLimits.assets else {
            throw UpdaterError("The latest release has no usable list of files.")
        }
        var assets: [UpdaterAsset] = []
        for item in list {
            guard let asset = item as? [String: Any],
                  let name = asset["name"] as? String, UpdaterNames.isSafeFileName(name),
                  let number = asset["size"] as? NSNumber,
                  CFGetTypeID(number) == CFNumberGetTypeID(), !CFNumberIsFloatType(number),
                  number.int64Value > 0 else { continue }
            if let state = asset["state"], (state as? String) != "uploaded" { continue }
            assets.append(UpdaterAsset(name: name, size: number.int64Value))
        }
        return UpdaterRelease(version: version, assets: assets)
    }

    /// True only for a JSON `false` (not `0`, not a string).
    private static func isFalse(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return false }
        return !number.boolValue
    }

    func asset(named name: String) -> UpdaterAsset? {
        let matches = assets.filter { $0.name == name }
        return matches.count == 1 ? matches[0] : nil
    }
}

/// The files of a release the helper needs, found by their exact names.
struct UpdaterAssetChoice: Equatable {
    let manifest: UpdaterAsset
    let updateZip: UpdaterAsset
    let fullZip: UpdaterAsset

    static func select(from release: UpdaterRelease, appName: String) throws -> UpdaterAssetChoice {
        let version = release.version
        guard let manifest = release.asset(named: UpdaterNames.manifestName(app: appName, version: version)),
              manifest.size <= UpdaterLimits.manifestBytes else {
            throw UpdaterError("Release \(version) has no \(UpdaterNames.manifestName(app: appName, version: version)).")
        }
        guard let zip = release.asset(named: UpdaterNames.updateZipName(app: appName, version: version)),
              zip.size <= UpdaterLimits.updateZipBytes else {
            throw UpdaterError("Release \(version) has no \(UpdaterNames.updateZipName(app: appName, version: version)).")
        }
        guard let full = release.asset(named: UpdaterNames.fullZipName(app: appName, version: version)),
              full.size <= UpdaterLimits.fullZipBytes else {
            throw UpdaterError("Release \(version) has no \(UpdaterNames.fullZipName(app: appName, version: version)).")
        }
        return UpdaterAssetChoice(manifest: manifest, updateZip: zip, fullZip: full)
    }
}
