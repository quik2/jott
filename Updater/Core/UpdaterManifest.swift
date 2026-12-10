import Foundation

/// `<App>-<version>.update.json`, published with every release:
///
/// ```json
/// {
///   "format": 1,
///   "version": "1.2.3",
///   "minimumSystemVersion": "26.0",
///   "updateZip": { "name": "Jott-1.2.3.update.zip", "sha256": "…", "size": 15000000 },
///   "fullZip": { "name": "Jott-1.2.3.full.zip", "sha256": "…", "size": 800000000 },
///   "models": [ { "name": "ggml-large-v3-turbo-q8_0.bin", "sha256": "…", "size": 874188075 } ]
/// }
/// ```
///
/// `models` are the files the new version expects in
/// `Contents/Resources/Models`; the update zip leaves them out. `fullZip` is
/// the whole app, models included, for a release whose models changed. The
/// helper never downloads or mounts the disk image.
struct UpdaterManifest: Equatable {
    struct File: Equatable {
        let name: String
        let sha256: String
        let size: Int64
    }

    static let format = 1

    let version: UpdaterVersion
    let minimumSystemVersion: UpdaterVersion
    let updateZip: File
    let fullZip: File
    let models: [File]

    static func parse(_ data: Data) throws -> UpdaterManifest {
        guard Int64(data.count) <= UpdaterLimits.manifestBytes,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw UpdaterError("The update description is not valid JSON.")
        }
        guard let format = integer(root["format"]), format == Int64(Self.format) else {
            throw UpdaterError("The update description has an unknown format.")
        }
        guard let versionText = root["version"] as? String, let version = UpdaterVersion(versionText) else {
            throw UpdaterError("The update description has no valid version.")
        }
        guard let minimumText = root["minimumSystemVersion"] as? String,
              let minimum = UpdaterVersion(minimumText) else {
            throw UpdaterError("The update description has no valid minimum macOS version.")
        }
        guard let zip = file(root["updateZip"], limit: UpdaterLimits.updateZipBytes) else {
            throw UpdaterError("The update description has no valid update zip entry.")
        }
        guard let full = file(root["fullZip"], limit: UpdaterLimits.fullZipBytes) else {
            throw UpdaterError("The update description has no valid full zip entry.")
        }
        guard let list = root["models"] as? [Any], (1...UpdaterLimits.models).contains(list.count) else {
            throw UpdaterError("The update description has no valid list of model files.")
        }
        var models: [File] = []
        for item in list {
            guard let model = file(item, limit: UpdaterLimits.modelBytes) else {
                throw UpdaterError("The update description has an invalid model entry.")
            }
            models.append(model)
        }
        guard Set(models.map(\.name)).count == models.count else {
            throw UpdaterError("The update description names a model file twice.")
        }
        return UpdaterManifest(version: version, minimumSystemVersion: minimum, updateZip: zip, fullZip: full, models: models)
    }

    /// Sorted keys and no extra spaces, so the same release always gives the same bytes.
    func encoded() -> Data {
        func object(_ file: File) -> [String: Any] { ["name": file.name, "sha256": file.sha256, "size": file.size] }
        let root: [String: Any] = [
            "format": Self.format,
            "version": version.text,
            "minimumSystemVersion": minimumSystemVersion.text,
            "updateZip": object(updateZip),
            "fullZip": object(fullZip),
            "models": models.map(object),
        ]
        // Every value is a string, an integer, or an array or dictionary of those.
        let data = try! JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .prettyPrinted])
        return data + Data("\n".utf8)
    }

    /// Checks that the names in the manifest are the ones a release of this
    /// app and version must use.
    func check(appName: String, releaseVersion: UpdaterVersion) throws {
        guard version == releaseVersion, version.text == releaseVersion.text else {
            throw UpdaterError("The update description is for version \(version), not \(releaseVersion).")
        }
        guard updateZip.name == UpdaterNames.updateZipName(app: appName, version: version) else {
            throw UpdaterError("The update description names an unexpected zip file.")
        }
        guard fullZip.name == UpdaterNames.fullZipName(app: appName, version: version) else {
            throw UpdaterError("The update description names an unexpected full zip.")
        }
    }

    private static func integer(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID(),
              !CFNumberIsFloatType(number) else { return nil }
        return number.int64Value
    }

    private static func file(_ value: Any?, limit: Int64) -> File? {
        guard let dict = value as? [String: Any],
              let name = dict["name"] as? String, UpdaterNames.isSafeFileName(name),
              let sha = dict["sha256"] as? String, UpdaterNames.isSHA256(sha),
              let size = integer(dict["size"]), size > 0, size <= limit else { return nil }
        return File(name: name, sha256: sha, size: size)
    }
}
