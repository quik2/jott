#if JOT_UPDATER_TESTING
import Foundation

/// Overrides for `make updater-test` only. This file compiles to nothing
/// unless the helper is built with `-D JOT_UPDATER_TESTING`, which only the
/// test target does; a normal or release build contains none of it (the
/// test checks this with `strings`).
///
/// - JOT_UPDATER_TEST_SERVER: a loopback server (`http://127.0.0.1:<port>`)
///   standing in for both api.github.com and github.com. Nothing else is
///   allowed, not even other hosts on the Mac.
/// - JOT_UPDATER_TEST_UPDATES_DIR: the Updates folder, so a test never
///   touches the real one.
/// - JOT_UPDATER_TEST_ALLOW_DEVELOPMENT=1: accept any Apple-issued signature
///   in place of a Developer ID, and skip the notarization check. The
///   designated-requirement check still applies.
/// - JOT_UPDATER_TEST_LAUNCH_TIMEOUT: seconds to wait for the launch marker.
///
/// For `fetch-model`:
/// - JOT_UPDATER_TEST_SERVER also stands in for Hugging Face, at
///   `<server>/hf/<repository>/resolve/<revision>/<file>`.
/// - JOT_UPDATER_TEST_MODELS_DIR: the Models folder.
/// - JOT_UPDATER_TEST_MODEL_CATALOG: a JSON file that replaces the catalog
///   and its sources, so small stand-in files can be served:
///   `[{"name", "repository", "revision", "files": [{"name", "size", "sha256"}]}]`.
/// - JOT_UPDATER_TEST_FREE_BYTES: the free space to report.
enum UpdaterTesting {
    static func apply(to configuration: inout UpdaterConfiguration) throws {
        let environment = ProcessInfo.processInfo.environment
        if let server = environment["JOT_UPDATER_TEST_SERVER"] {
            guard let url = URL(string: server), url.scheme == "http", url.host == "127.0.0.1",
                  url.path.isEmpty || url.path == "/" else {
                throw UpdaterError("JOT_UPDATER_TEST_SERVER must be http://127.0.0.1:<port>.")
            }
            let base = URL(string: "http://127.0.0.1:\(url.port ?? 80)")!
            configuration.apiBase = base.appendingPathComponent("api")
            configuration.downloadBase = base
            configuration.urlPolicy = UpdaterURLPolicy(allowedHosts: ["127.0.0.1"], plainHTTPHosts: ["127.0.0.1"])
            configuration.modelBase = base.appendingPathComponent("hf")
            configuration.modelURLPolicy = configuration.urlPolicy
        }
        if let directory = environment["JOT_UPDATER_TEST_MODELS_DIR"] {
            configuration.modelsDirectory = URL(fileURLWithPath: directory, isDirectory: true)
        }
        if let path = environment["JOT_UPDATER_TEST_MODEL_CATALOG"] {
            (configuration.modelCatalog, configuration.modelSources) = try catalog(URL(fileURLWithPath: path))
        }
        if let text = environment["JOT_UPDATER_TEST_FREE_BYTES"], let bytes = Int64(text), bytes >= 0 {
            configuration.availableCapacity = { _ in bytes }
        }
        if let directory = environment["JOT_UPDATER_TEST_UPDATES_DIR"] {
            configuration.updatesDirectory = URL(fileURLWithPath: directory, isDirectory: true)
        }
        if environment["JOT_UPDATER_TEST_ALLOW_DEVELOPMENT"] == "1" {
            configuration.trustRequirement = "anchor apple generic"
            configuration.requiresNotarization = false
        }
        if let text = environment["JOT_UPDATER_TEST_LAUNCH_TIMEOUT"], let seconds = TimeInterval(text), seconds > 0 {
            configuration.launchTimeout = seconds
        }
    }

    private static func catalog(_ file: URL) throws -> ([PolishModel], [String: PolishModelSource]) {
        guard let data = try? Data(contentsOf: file),
              let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            throw UpdaterError("JOT_UPDATER_TEST_MODEL_CATALOG is not a JSON list.")
        }
        var models: [PolishModel] = []
        var sources: [String: PolishModelSource] = [:]
        for entry in list {
            guard let name = entry["name"] as? String, let repository = entry["repository"] as? String,
                  let revision = entry["revision"] as? String, let files = entry["files"] as? [[String: Any]] else {
                throw UpdaterError("JOT_UPDATER_TEST_MODEL_CATALOG has an incomplete model.")
            }
            let parsed = try files.map { file -> PolishModelFile in
                guard let fileName = file["name"] as? String, let size = (file["size"] as? NSNumber)?.int64Value,
                      let sha256 = file["sha256"] as? String else {
                    throw UpdaterError("JOT_UPDATER_TEST_MODEL_CATALOG has an incomplete file.")
                }
                return PolishModelFile(name: fileName, size: size, sha256: sha256)
            }
            models.append(PolishModel(name: name, publisher: "test", licence: "test", requiredMemoryGB: nil, files: parsed))
            sources[name] = PolishModelSource(repository: repository, revision: revision)
        }
        return (models, sources)
    }
}
#endif
