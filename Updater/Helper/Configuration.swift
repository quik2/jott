import Darwin
import Foundation

/// Where the helper runs and what it may do. Built from the app the helper
/// sits in (`<App>.app/Contents/Helpers/JotUpdater`); only the testing build
/// can change it (`Testing.swift`).
struct UpdaterConfiguration {
    /// The `Info.plist` key that names the GitHub repository updates come
    /// from, stamped in by `Tools/release.sh`. Absent in ordinary builds,
    /// which therefore never check for updates.
    static let repositoryKey = "JotUpdateRepository"

    var installedApp: URL
    var appName: String
    var bundleID: String
    var installedVersion: UpdaterVersion
    var repository: String?
    var updatesDirectory: URL
    var apiBase: URL
    var downloadBase: URL
    var urlPolicy: UpdaterURLPolicy
    /// What the installed app must satisfy before the helper checks for or
    /// installs anything.
    var trustRequirement: String
    var requiresNotarization: Bool
    var launchTimeout: TimeInterval

    /// `fetch-model`: where Polish's models go, what they are, where they come
    /// from and which hosts may serve them. Works in every build: it needs no
    /// update source and no Developer ID signature.
    var modelsDirectory: URL
    var modelCatalog: [PolishModel]
    var modelSources: [String: PolishModelSource]
    var modelBase: URL
    var modelURLPolicy: UpdaterURLPolicy
    /// Free space on the volume holding `folder`, for important use.
    var availableCapacity: (_ folder: URL) -> Int64?

    var userAgent: String { "\(appName)-Updater/\(installedVersion.text)" }
    var stagedApp: URL { updatesDirectory.appendingPathComponent("staged/\(appName).app") }
    var workDirectory: URL { updatesDirectory.appendingPathComponent("work") }
    var statusFile: URL { updatesDirectory.appendingPathComponent("status.json") }
    var launchedMarker: URL { updatesDirectory.appendingPathComponent("launched") }
    var installRecord: URL { updatesDirectory.appendingPathComponent("install.json") }
    var modelStatusFile: URL { modelsDirectory.appendingPathComponent("status.json") }

    /// The app this helper belongs to: three levels up from the executable.
    static func enclosingApp() throws -> URL {
        guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else {
            throw UpdaterError("Cannot find the helper's own location.")
        }
        let helpers = executable.deletingLastPathComponent()
        let contents = helpers.deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        guard helpers.lastPathComponent == "Helpers", contents.lastPathComponent == "Contents",
              app.pathExtension == "app" else {
            throw UpdaterError("The helper must run from <App>.app/Contents/Helpers.")
        }
        return app
    }

    struct AppInfo {
        let name: String
        let bundleID: String
        let version: UpdaterVersion
        let minimumSystem: UpdaterVersion?
        let repository: String?
    }

    /// Reads an app's Info.plist directly (no `Bundle` cache, which could
    /// return stale values after the app is replaced).
    static func appInfo(_ app: URL) throws -> AppInfo {
        guard let plist = Files.readPlist(app.appendingPathComponent("Contents/Info.plist")) else {
            throw UpdaterError("\(app.lastPathComponent) has no readable Info.plist.")
        }
        guard let name = plist["CFBundleName"] as? String, UpdaterNames.isSafeFileName(name),
              let bundleID = plist["CFBundleIdentifier"] as? String, !bundleID.isEmpty, bundleID.utf8.count <= 255,
              let versionText = plist["CFBundleShortVersionString"] as? String,
              let version = UpdaterVersion(versionText) else {
            throw UpdaterError("\(app.lastPathComponent) has no valid name, identifier or version.")
        }
        let minimum = (plist["LSMinimumSystemVersion"] as? String).flatMap { UpdaterVersion($0) }
        var repository: String?
        if let value = plist[repositoryKey] {
            guard let slug = value as? String, UpdaterNames.isRepositorySlug(slug) else {
                throw UpdaterError("\(repositoryKey) is not of the form owner/name.")
            }
            repository = slug
        }
        return AppInfo(name: name, bundleID: bundleID, version: version, minimumSystem: minimum, repository: repository)
    }

    static func make() throws -> UpdaterConfiguration {
        let app = try enclosingApp()
        let info = try appInfo(app)
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw UpdaterError("No Application Support folder.")
        }
        var configuration = UpdaterConfiguration(
            installedApp: app,
            appName: info.name,
            bundleID: info.bundleID,
            installedVersion: info.version,
            repository: info.repository,
            updatesDirectory: support.appendingPathComponent("\(info.name)/Updates", isDirectory: true),
            apiBase: URL(string: UpdaterHosts.apiBase)!,
            downloadBase: URL(string: UpdaterHosts.downloadBase)!,
            urlPolicy: .release,
            trustRequirement: CodeSignature.developerIDRequirement,
            requiresNotarization: true,
            launchTimeout: UpdaterLimits.launchTimeout,
            modelsDirectory: support.appendingPathComponent("\(info.name)/Models", isDirectory: true),
            modelCatalog: PolishModelCatalog.models,
            modelSources: PolishModelSources.sources,
            modelBase: URL(string: PolishModelHosts.base)!,
            modelURLPolicy: .models,
            availableCapacity: { folder in
                (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                    .volumeAvailableCapacityForImportantUsage
            })
        #if JOT_UPDATER_TESTING
        try UpdaterTesting.apply(to: &configuration)
        #endif
        return configuration
    }

    static var currentSystem: UpdaterVersion {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return UpdaterVersion("\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)") ?? UpdaterVersion("0")!
    }
}

/// Reads and writes `status.json`.
struct StatusStore {
    let configuration: UpdaterConfiguration

    func load() -> UpdaterStatus? {
        guard let data = try? Data(contentsOf: configuration.statusFile) else { return nil }
        return UpdaterStatus.decode(data)
    }

    func save(_ state: UpdaterStatus.State, version: String? = nil, error: String? = nil, failedVersion: String? = nil) {
        let status = UpdaterStatus(state: state, version: version,
                                   installedVersion: (try? UpdaterConfiguration.appInfo(configuration.installedApp))?.version.text,
                                   checkedAt: Date(), lastError: error,
                                   failedVersion: failedVersion ?? load()?.failedVersion)
        try? Files.writeAtomically(status.encoded(), to: configuration.statusFile)
    }
}

/// One helper run at a time: an exclusive `flock` on `Updates/.lock` (or
/// `Models/.lock` for `fetch-model`), held until the process exits.
enum RunLock {
    private static var descriptor: Int32 = -1

    /// `waitUpTo` seconds for a run already in progress (0: fail at once).
    static func acquire(in directory: URL, waitUpTo: TimeInterval = 0,
                        busy: String = "Another update is already running.") throws {
        try Files.makePrivateDirectory(directory)
        let fd = open(directory.appendingPathComponent(".lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw UpdaterError("Cannot open the lock file.") }
        let deadline = Date().addingTimeInterval(waitUpTo)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard Date() < deadline else {
                close(fd)
                throw UpdaterError(busy)
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        descriptor = fd
    }
}
