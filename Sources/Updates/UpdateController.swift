import AppKit
import Combine
import Darwin
import Foundation

/// The app's side of updates. The app has no networking code: everything
/// that touches the network, downloads or installs is done by the helper at
/// `Contents/Helpers/JotUpdater` (Updater/). This class only
///
/// - starts `JotUpdater check` as a child process at launch and once a day,
///   when the build has an update source and the switch is on;
/// - reads the helper's status file (`Updates/status.json`);
/// - writes the `Updates/launched` marker early in every launch, which tells
///   the helper a freshly installed version started;
/// - at a quiet moment (at launch, or "Restart to Update" once no dictation
///   is in progress) starts `JotUpdater install --pid <this app>` detached
///   and quits, so the helper can replace the app and relaunch it.
@MainActor
final class UpdateController: ObservableObject {
    static let shared = UpdateController()

    /// "Keep Jott up to date". Default on.
    static let automaticUpdatesKey = "automatic_updates"
    /// The Info.plist key `Tools/release.sh` stamps with the GitHub
    /// repository. Absent in ordinary builds, which then show no Updates row.
    static let repositoryKey = "JotUpdateRepository"
    static let checkInterval: TimeInterval = 24 * 60 * 60
    /// The first check waits this long after launch, so it never competes
    /// with loading the speech model.
    static let firstCheckDelay: TimeInterval = 20
    /// An install attempted at launch for the same version within this time
    /// is not attempted again automatically (the Restart button still works).
    static let launchRetryInterval: TimeInterval = 15 * 60

    /// What Settings shows; nil when there is nothing to show.
    @Published private(set) var status: JotUpdateStatus?
    /// True while `JotUpdater check` runs.
    @Published private(set) var isChecking = false

    let repository: String?
    let isAvailable: Bool
    /// True while a dictation is recording, transcribing or being delivered;
    /// set by the app delegate. An install never starts while it is true.
    var isBusy: () -> Bool = { false }

    private let helper: URL
    private let updatesDirectory: URL?
    private let appVersion: String
    private var checkProcess: Process?
    private var dailyTimer: Timer?
    private var waitForQuiet: Timer?

    init(bundle: Bundle = .main) {
        let repository = bundle.object(forInfoDictionaryKey: Self.repositoryKey) as? String
        self.repository = repository.flatMap { UpdateStatusMapping.isRepository($0) ? $0 : nil }
        helper = bundle.bundleURL.appendingPathComponent("Contents/Helpers/JotUpdater")
        appVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        updatesDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("\(AppName.displayName)/Updates", isDirectory: true)
        isAvailable = self.repository != nil && FileManager.default.isExecutableFile(atPath: helper.path)
        UserDefaults.standard.register(defaults: [Self.automaticUpdatesKey: true])
        reload()
    }

    var automaticUpdates: Bool {
        get { UserDefaults.standard.bool(forKey: Self.automaticUpdatesKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.automaticUpdatesKey)
            reload()
            if newValue { check() }
        }
    }

    private var enabled: Bool { isAvailable && automaticUpdates }

    // MARK: - Launch

    /// The first thing at launch: says "this version started" to a helper
    /// that may be waiting for it. Written only where the helper has made
    /// its folder, so builds without updates create nothing.
    func writeLaunchMarker() {
        guard let folder = updatesDirectory, FileManager.default.fileExists(atPath: folder.path) else { return }
        try? Data((appVersion + "\n").utf8).write(to: folder.appendingPathComponent("launched"), options: .atomic)
    }

    /// If a verified update is waiting, starts the install and quits; the
    /// helper relaunches the app. Returns true when the app is quitting.
    func installAtLaunchIfReady() -> Bool {
        guard enabled, case .ready(let version) = status, !recentlyAttempted(version) else { return false }
        return install(version: version)
    }

    /// Checks now (after a short delay) and then once a day.
    func startChecking() {
        guard isAvailable else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.firstCheckDelay) { [weak self] in
            MainActor.assumeIsolated { self?.check() }
        }
        dailyTimer = Timer.scheduledTimer(withTimeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    // MARK: - Actions

    /// "Restart to Update": waits until no dictation is in progress, then
    /// installs and quits.
    func restartToUpdate() {
        guard enabled, case .ready(let version) = status else { return }
        guard isBusy() else {
            _ = install(version: version)
            return
        }
        guard waitForQuiet == nil else { return }
        waitForQuiet = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, !self.isBusy() else { return }
                timer.invalidate()
                self.waitForQuiet = nil
                if case .ready(let version) = self.status { _ = self.install(version: version) }
            }
        }
    }

    /// Settings' "Check Now": the same check as the daily one, at once.
    func checkNow() { check() }

    /// Opens the release page in the browser. The app itself fetches nothing.
    func openReleasePage() {
        guard let url = UpdateStatusMapping.releasePage(repository: repository) else { return }
        NSWorkspace.shared.open(url)
    }

    /// Re-reads the helper's status file.
    func reload() {
        guard enabled, let folder = updatesDirectory,
              let data = try? Data(contentsOf: folder.appendingPathComponent("status.json")) else {
            status = nil
            return
        }
        status = UpdateStatusMapping.status(from: UpdaterStatus.decode(data), appVersion: appVersion)
    }

    // MARK: - Helper processes

    /// `JotUpdater check` as a child process, off the main thread; the status
    /// is re-read when it ends.
    private func check() {
        guard enabled, checkProcess == nil else { return }
        let process = Process()
        process.executableURL = helper
        process.arguments = ["check"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.checkProcess = nil
                    self?.isChecking = false
                    self?.reload()
                }
            }
        }
        do {
            try process.run()
            checkProcess = process
            isChecking = true
        } catch {
            reload()
        }
    }

    /// Starts `JotUpdater install --pid <pid>` in its own session, so it
    /// outlives the app, then quits the app.
    private func install(version: String) -> Bool {
        guard spawnDetached([helper.path, "install", "--pid", String(getpid())]) else { return false }
        recordAttempt(version)
        NSApp.terminate(nil)
        return true
    }

    private func spawnDetached(_ arguments: [String]) -> Bool {
        var attributes: posix_spawnattr_t?
        var actions: posix_spawn_file_actions_t?
        posix_spawnattr_init(&attributes)
        posix_spawn_file_actions_init(&actions)
        defer {
            posix_spawnattr_destroy(&attributes)
            posix_spawn_file_actions_destroy(&actions)
        }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        let argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = [strdup("PATH=/usr/bin:/bin:/usr/sbin:/sbin"), nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        return posix_spawn(&pid, helper.path, &actions, &attributes, argv, envp) == 0
    }

    // A launch-time install that keeps failing must not quit the app on
    // every launch. The attempt is remembered in the Updates folder.
    private var attemptFile: URL? { updatesDirectory?.appendingPathComponent("install-attempt") }

    private func recordAttempt(_ version: String) {
        guard let file = attemptFile else { return }
        try? Data("\(version) \(Int(Date().timeIntervalSince1970))\n".utf8).write(to: file, options: .atomic)
    }

    private func recentlyAttempted(_ version: String) -> Bool {
        guard let file = attemptFile, let text = try? String(contentsOf: file, encoding: .utf8) else { return false }
        let parts = text.split(separator: " ").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard parts.count == 2, parts[0] == version, let when = TimeInterval(parts[1]) else { return false }
        return Date().timeIntervalSince1970 - when < Self.launchRetryInterval
    }
}
