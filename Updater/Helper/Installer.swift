import Darwin
import Foundation

/// `JotUpdater install --pid <pid>`: waits for the app to quit, swaps the
/// staged app into place, relaunches it, and rolls back if the new version
/// does not report that it launched.
enum Installer {
    private static let sidePrefix = "-update-"

    static func run(_ c: UpdaterConfiguration, pid: pid_t) throws -> Int32 {
        // The process to wait for must be this app (or already gone).
        if Processes.isRunning(pid) {
            let executables = c.installedApp.resolvingSymlinksInPath().path + "/Contents/MacOS/"
            guard Processes.executablePath(of: pid)?.hasPrefix(executables) == true else {
                say("Process \(pid) is not \(c.appName); not installing.")
                return 1
            }
        }
        // The app quits right after starting this. If the install cannot go
        // ahead, open the app again once it has quit, so it is never left closed.
        do {
            try RunLock.acquire(in: c.updatesDirectory, waitUpTo: UpdaterLimits.lockWait)
        } catch {
            return bailOut(c, pid: pid, "\(error)")
        }
        let store = StatusStore(configuration: c)
        guard let status = store.load(), status.state == .ready,
              let versionText = status.version, let version = UpdaterVersion(versionText),
              Files.isRealDirectory(c.stagedApp) else {
            return bailOut(c, pid: pid, "No update is ready to install.")
        }
        if let problem = Verifier.installLocationProblem(c.installedApp) {
            store.save(.needsManualUpdate, version: versionText, error: problem)
            return bailOut(c, pid: pid, "Cannot install: \(problem)")
        }
        guard Processes.waitForExit(pid, timeout: UpdaterLimits.appExitTimeout),
              Processes.running(inside: c.installedApp).isEmpty else {
            store.save(.ready, version: versionText, error: "\(c.appName) did not quit, so the update was not installed.")
            say("\(c.appName) is still running; not installing.")
            return 1
        }

        // From here the app is closed. Every way out either leaves the new
        // version running or relaunches the old one.
        store.save(.installing, version: versionText)
        let previous = (try? UpdaterConfiguration.appInfo(c.installedApp))?.version.text ?? c.installedVersion.text

        // Bring the new app next to the installed one, on the same volume, so
        // the swap below is a single rename, and verify that copy: the staged
        // one has sat in the user's folder since `check`.
        let parent = c.installedApp.deletingLastPathComponent()
        let side = parent.appendingPathComponent(".\(c.appName)\(sidePrefix)\(UUID().uuidString.prefix(8))", isDirectory: true)
        let incoming = side.appendingPathComponent(c.installedApp.lastPathComponent)
        do {
            try Files.makePrivateDirectory(side)
            if Files.deviceID(c.stagedApp) == Files.deviceID(parent) {
                try FileManager.default.moveItem(at: c.stagedApp, to: incoming)
            } else {
                let copy = try SystemTool.run("/usr/bin/ditto", ["--noqtn", "--noacl", c.stagedApp.path, incoming.path], timeout: 1800)
                guard copy.succeeded else { throw UpdaterError("The update could not be copied next to the installed app.") }
            }
            Files.remove(c.stagedApp.deletingLastPathComponent())
            guard Files.isRealDirectory(incoming) else { throw UpdaterError("The staged update is not a folder.") }
            Files.removeQuarantine(incoming)
            let evaluation = try Checker.evaluate(c, candidate: incoming, release: version)
            if case let .refuse(reason) = evaluation.verdict { throw UpdaterError(reason.description) }
            try writeRecord(c, side: side, from: previous, to: versionText)
            // Atomic swap: the new app takes the installed path; the old one
            // moves to `incoming`, which is now the backup.
            guard renamex_np(incoming.path, c.installedApp.path, UInt32(RENAME_SWAP)) == 0 else {
                throw UpdaterError("Could not replace the app: \(String(cString: strerror(errno))).")
            }
        } catch {
            let message = (error as? UpdaterError)?.message ?? "\(error)"
            Files.remove(side)
            Files.remove(c.installRecord)
            Files.remove(c.stagedApp.deletingLastPathComponent())
            _ = launch(c.installedApp)
            store.save(.failed, version: versionText, error: message)
            say("Did not install \(version): \(message)")
            return 1
        }
        let backup = incoming

        Files.remove(c.launchedMarker)
        if launch(c.installedApp), waitForMarker(c, version: version) {
            Files.remove(side)
            Files.remove(c.installRecord)
            store.save(.upToDate)
            say("Installed version \(version).")
            return 0
        }

        // The new version did not say it launched: put the old one back.
        Processes.stop(Processes.running(inside: c.installedApp))
        guard renamex_np(backup.path, c.installedApp.path, UInt32(RENAME_SWAP)) == 0 else {
            store.save(.failed, version: versionText,
                       error: "Version \(version) did not start, and version \(previous) could not be restored. It is in \(side.path).",
                       failedVersion: versionText)
            say("Rollback failed; the previous version is in \(side.path).")
            return 1
        }
        Files.remove(side)
        Files.remove(c.installRecord)
        _ = launch(c.installedApp)
        store.save(.failed, version: versionText,
                   error: "Version \(version) did not start, so version \(previous) was restored.", failedVersion: versionText)
        say("Version \(version) did not start; restored \(previous).")
        return 1
    }

    /// Gives up without installing: waits for the app to quit, then opens it again.
    private static func bailOut(_ c: UpdaterConfiguration, pid: pid_t, _ message: String) -> Int32 {
        say(message)
        if Processes.waitForExit(pid, timeout: UpdaterLimits.appExitTimeout),
           Processes.running(inside: c.installedApp).isEmpty {
            _ = launch(c.installedApp)
        }
        return 1
    }

    private static func launch(_ app: URL) -> Bool {
        (try? SystemTool.run("/usr/bin/open", [app.path], timeout: 30))?.succeeded ?? false
    }

    /// The app writes its version to `Updates/launched` once it has started.
    private static func waitForMarker(_ c: UpdaterConfiguration, version: UpdaterVersion) -> Bool {
        let deadline = Date().addingTimeInterval(c.launchTimeout)
        while Date() < deadline {
            if let data = try? Data(contentsOf: c.launchedMarker), data.count < 64,
               let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               text == version.text {
                return true
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return false
    }

    private static func writeRecord(_ c: UpdaterConfiguration, side: URL, from: String, to: String) throws {
        let record: [String: String] = ["side": side.lastPathComponent, "from": from, "to": to]
        try Files.writeAtomically(try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]), to: c.installRecord)
    }

    /// Cleans up after an `install` that was interrupted (the helper was
    /// killed or the Mac shut down): removes the side folder once the
    /// outcome is clear. Only a folder next to the installed app whose name
    /// the helper itself would have chosen is ever removed.
    static func recoverInterruptedInstall(_ c: UpdaterConfiguration) {
        guard let data = try? Data(contentsOf: c.installRecord), data.count < 4096,
              let record = (try? JSONSerialization.jsonObject(with: data)) as? [String: String],
              let sideName = record["side"], let to = record["to"], let from = record["from"] else {
            Files.remove(c.installRecord)
            return
        }
        let prefix = ".\(c.appName)\(sidePrefix)"
        guard sideName.hasPrefix(prefix), !sideName.contains("/"), sideName.utf8.count == prefix.utf8.count + 8 else {
            Files.remove(c.installRecord)
            return
        }
        let side = c.installedApp.deletingLastPathComponent().appendingPathComponent(sideName)
        let installed = (try? UpdaterConfiguration.appInfo(c.installedApp))?.version.text
        let marker = (try? String(contentsOf: c.launchedMarker, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        if (installed == to && marker == to) || installed == from {
            Files.remove(side)
            Files.remove(c.installRecord)
        }
    }
}
