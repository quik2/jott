import Foundation

/// `JotUpdater check`: looks for a newer release, downloads it, verifies it
/// and stages it under `Updates/staged/`. Never touches the installed app.
enum Checker {
    static func run(_ c: UpdaterConfiguration) throws -> Int32 {
        try RunLock.acquire(in: c.updatesDirectory)
        let store = StatusStore(configuration: c)
        Installer.recoverInterruptedInstall(c)
        Files.remove(c.workDirectory)

        guard let repository = c.repository else {
            Files.remove(c.stagedApp.deletingLastPathComponent())
            store.save(.off)
            say("Updates are off: this build has no update source.")
            return 0
        }
        guard CodeSignature.problem(c.installedApp, requirement: try CodeSignature.requirement(c.trustRequirement)) == nil else {
            Files.remove(c.stagedApp.deletingLastPathComponent())
            store.save(.development)
            say("Updates are off for development builds.")
            return 0
        }
        do {
            return try check(c, repository: repository, store: store)
        } catch let error as UpdaterError {
            Files.remove(c.workDirectory)
            store.save(.failed, error: error.message)
            say("Couldn't check for updates: \(error.message)")
            return 1
        }
    }

    private static func check(_ c: UpdaterConfiguration, repository: String, store: StatusStore) throws -> Int32 {
        let downloader = Downloader(policy: c.urlPolicy, userAgent: c.userAgent)
        guard let releaseURL = UpdaterURLs.latestRelease(apiBase: c.apiBase, repository: repository) else {
            throw UpdaterError("The update source is not valid.")
        }
        let release = try UpdaterRelease.parse(
            downloader.get(releaseURL, limit: UpdaterLimits.releaseJSONBytes, timeout: UpdaterLimits.metadataTimeout))
        let latest = release.version

        switch UpdaterAvailability.of(latest: latest, installed: c.installedVersion, failedVersion: store.load()?.failedVersion) {
        case .upToDate:
            Files.remove(c.stagedApp.deletingLastPathComponent())
            store.save(.upToDate)
            say("Up to date (\(c.installedVersion)); the latest release is \(latest).")
            return 0
        case .skippedFailed:
            store.save(.failed, version: latest.text,
                       error: "Version \(latest) did not start after it was installed, so it was rolled back. Waiting for a newer release.")
            say("Skipping \(latest): it did not start when it was installed before.")
            return 0
        case .available:
            break
        }

        // Already staged and still valid: nothing to download.
        if Files.isRealDirectory(c.stagedApp),
           (try? UpdaterConfiguration.appInfo(c.stagedApp))?.version == latest,
           (try? evaluate(c, candidate: c.stagedApp, release: latest))?.verdict == .install {
            store.save(.ready, version: latest.text)
            say("Version \(latest) is ready.")
            return 0
        }
        Files.remove(c.stagedApp.deletingLastPathComponent())

        if let problem = Verifier.installLocationProblem(c.installedApp) {
            store.save(.needsManualUpdate, version: latest.text, error: problem)
            say("Version \(latest) is available, but: \(problem)")
            return 0
        }

        let choice = try UpdaterAssetChoice.select(from: release, appName: c.appName)
        guard let manifestURL = UpdaterURLs.asset(downloadBase: c.downloadBase, repository: repository,
                                                  version: latest, name: choice.manifest.name) else {
            throw UpdaterError("The update source is not valid.")
        }
        let manifest = try UpdaterManifest.parse(
            downloader.get(manifestURL, limit: UpdaterLimits.manifestBytes, timeout: UpdaterLimits.metadataTimeout))
        try manifest.check(appName: c.appName, releaseVersion: latest)
        guard UpdaterConfiguration.currentSystem >= manifest.minimumSystemVersion else {
            store.save(.failed, version: latest.text,
                       error: "Version \(latest) needs macOS \(manifest.minimumSystemVersion) or later.")
            say("Version \(latest) needs macOS \(manifest.minimumSystemVersion) or later.")
            return 0
        }

        try Files.makePrivateDirectory(c.workDirectory)
        let candidate: URL
        if try installedModelsMatch(c, manifest: manifest) {
            say("Downloading \(manifest.updateZip.name) (\(manifest.updateZip.size) bytes).")
            candidate = try stageFromZip(c, repository: repository, manifest: manifest, downloader: downloader)
        } else {
            say("This release changes the speech model; downloading \(manifest.fullZip.name) (\(manifest.fullZip.size) bytes).")
            candidate = try stageFromFullZip(c, repository: repository, manifest: manifest, choice: choice,
                                             downloader: downloader)
        }

        let evaluation = try evaluate(c, candidate: candidate, release: latest)
        if case let .refuse(reason) = evaluation.verdict {
            Files.remove(c.workDirectory)
            store.save(.failed, version: latest.text, error: reason.description)
            say("Refused version \(latest): \(reason)")
            return 1
        }

        try Files.makePrivateDirectory(c.stagedApp.deletingLastPathComponent())
        try FileManager.default.moveItem(at: candidate, to: c.stagedApp)
        Files.remove(c.workDirectory)
        store.save(.ready, version: latest.text)
        say("Version \(latest) is verified and ready to install.")
        return 0
    }

    static func evaluate(_ c: UpdaterConfiguration, candidate: URL, release: UpdaterVersion) throws -> Verifier.Evaluation {
        try Verifier.evaluate(candidate: candidate, installed: c.installedApp, releaseVersion: release,
                              trustRequirement: c.trustRequirement, requiresNotarization: c.requiresNotarization)
    }

    /// True if every model file the new version expects is in the installed
    /// app with the same size and SHA-256.
    static func installedModelsMatch(_ c: UpdaterConfiguration, manifest: UpdaterManifest) throws -> Bool {
        let folder = c.installedApp.appendingPathComponent("Contents/Resources/Models")
        for model in manifest.models {
            let file = folder.appendingPathComponent(model.name)
            guard Files.size(of: file) == model.size, try Files.sha256(of: file) == model.sha256 else { return false }
        }
        return true
    }

    /// Downloads the update zip, checks its size and SHA-256 and its entry
    /// list, unpacks it with ditto, and adds the model files from the
    /// installed app. Returns the unpacked app.
    static func stageFromZip(_ c: UpdaterConfiguration, repository: String, manifest: UpdaterManifest,
                             downloader: Downloader) throws -> URL {
        guard let url = UpdaterURLs.asset(downloadBase: c.downloadBase, repository: repository,
                                          version: manifest.version, name: manifest.updateZip.name) else {
            throw UpdaterError("The update source is not valid.")
        }
        let zip = c.workDirectory.appendingPathComponent(manifest.updateZip.name)
        try downloader.get(url, limit: manifest.updateZip.size, timeout: UpdaterLimits.updateZipTimeout, to: zip)
        try checkFile(zip, against: manifest.updateZip, what: "update zip")
        let app = try unpackZip(zip, appFolder: "\(c.appName).app", into: c.workDirectory.appendingPathComponent("unpacked"))
        try addModels(manifest.models, from: c.installedApp, to: app)
        return app
    }

    static func checkFile(_ file: URL, against expected: UpdaterManifest.File, what: String) throws {
        guard Files.size(of: file) == expected.size else {
            throw UpdaterError("The \(what) is not the published size.")
        }
        guard try Files.sha256(of: file) == expected.sha256 else {
            throw UpdaterError("The \(what) does not match its published SHA-256.")
        }
    }

    /// Checks the zip's entries (one top-level `<App>.app`, no absolute or
    /// `..` paths, no symbolic links), then unpacks it without resource
    /// forks, extended attributes, quarantine or ACLs.
    static func unpackZip(_ zip: URL, appFolder: String, into folder: URL) throws -> URL {
        let names = try SystemTool.run("/usr/bin/zipinfo", ["-1", zip.path], timeout: 60)
        guard names.succeeded else { throw UpdaterError("The update zip cannot be read.") }
        let list = names.output.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        if let problem = UpdaterZipListing.problem(names: list, appFolder: appFolder) { throw UpdaterError(problem) }
        let long = try SystemTool.run("/usr/bin/zipinfo", [zip.path], timeout: 60)
        guard long.succeeded, !UpdaterZipListing.containsSymbolicLink(longListing: long.output) else {
            throw UpdaterError("The update zip contains a symbolic link.")
        }
        Files.remove(folder)
        try Files.makePrivateDirectory(folder)
        let unzip = try SystemTool.run("/usr/bin/ditto", ["-x", "-k", "--norsrc", "--noextattr", "--noqtn", "--noacl",
                                                          zip.path, folder.path], timeout: 600)
        guard unzip.succeeded else { throw UpdaterError("The update zip could not be unpacked.") }
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let app = folder.appendingPathComponent(appFolder)
        guard contents == [appFolder], Files.isDirectory(app) else {
            throw UpdaterError("The update zip did not unpack to a single \(appFolder).")
        }
        return app
    }

    /// Copies (clones) the model files the manifest names from `source` into
    /// `app`. Each source file must have the published size and SHA-256.
    static func addModels(_ models: [UpdaterManifest.File], from source: URL, to app: URL) throws {
        let from = source.appendingPathComponent("Contents/Resources/Models")
        let to = app.appendingPathComponent("Contents/Resources/Models")
        if !Files.isDirectory(to) {
            try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
        }
        for model in models {
            let destination = to.appendingPathComponent(model.name)
            guard !Files.exists(destination) else {
                throw UpdaterError("The update zip already contains \(model.name).")
            }
            let file = from.appendingPathComponent(model.name)
            try checkFile(file, against: model, what: "model file \(model.name)")
            try Files.cloneOrCopy(file, to: destination)
        }
    }

    /// When the model files change: download the full zip (the whole app,
    /// models included), check its size and SHA-256 and its entry list, and
    /// unpack it. No disk image is ever mounted.
    static func stageFromFullZip(_ c: UpdaterConfiguration, repository: String, manifest: UpdaterManifest,
                                 choice: UpdaterAssetChoice, downloader: Downloader) throws -> URL {
        let expected = manifest.fullZip
        guard choice.fullZip.name == expected.name,
              let url = UpdaterURLs.asset(downloadBase: c.downloadBase, repository: repository,
                                          version: manifest.version, name: expected.name) else {
            throw UpdaterError("The release's full zip does not match its update description.")
        }
        let zip = c.workDirectory.appendingPathComponent(expected.name)
        try downloader.get(url, limit: expected.size, timeout: UpdaterLimits.fullZipTimeout, to: zip)
        try checkFile(zip, against: expected, what: "full zip")
        return try unpackZip(zip, appFolder: "\(c.appName).app", into: c.workDirectory.appendingPathComponent("unpacked"))
    }
}

func say(_ line: String) {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}
