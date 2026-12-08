import Foundation
import Security

/// Commands `Tools/release.sh` runs on the machine that builds a release.
/// They read local files only and never use the network.
enum ReleaseTools {
    /// `JotUpdater manifest --app <App.app> --zip <small zip> --full-zip <full zip>`:
    /// prints the update description for a release built from `app`.
    static func manifest(app: URL, zip: URL, fullZip: URL) throws -> Int32 {
        let info = try UpdaterConfiguration.appInfo(app)
        guard let minimum = info.minimumSystem else { throw UpdaterError("The app has no LSMinimumSystemVersion.") }
        func describe(_ file: URL) throws -> UpdaterManifest.File {
            guard UpdaterNames.isSafeFileName(file.lastPathComponent), let size = Files.size(of: file) else {
                throw UpdaterError("\(file.lastPathComponent) is not a usable file.")
            }
            return UpdaterManifest.File(name: file.lastPathComponent, sha256: try Files.sha256(of: file), size: size)
        }
        let modelsFolder = app.appendingPathComponent("Contents/Resources/Models")
        let names = try FileManager.default.contentsOfDirectory(atPath: modelsFolder.path).filter { !$0.hasPrefix(".") }.sorted()
        let models = try names.map { try describe(modelsFolder.appendingPathComponent($0)) }
        let manifest = UpdaterManifest(version: info.version, minimumSystemVersion: minimum,
                                       updateZip: try describe(zip), fullZip: try describe(fullZip), models: models)
        // Round-trip through the parser, so a release never publishes a description the helper would reject.
        let data = manifest.encoded()
        let parsed = try UpdaterManifest.parse(data)
        try parsed.check(appName: info.name, releaseVersion: info.version)
        FileHandle.standardOutput.write(data)
        return 0
    }

    /// `JotUpdater verify-release --app <App.app> --manifest <json> --zip <small zip> --full-zip <full zip>`:
    /// the release self-test. Rebuilds the app from the update zip plus the
    /// app's model files exactly as `check` would, then runs the design's
    /// checks 1 to 6 against it with `app` in the role of the installed copy
    /// (6 is "the version is the release's"; "newer" cannot apply to the same
    /// version). Does the same for the full zip, and checks the nested helper.
    /// Prints one PASS/FAIL line per check; exits 0 only if all pass.
    static func verifyRelease(app: URL, manifestFile: URL, zip: URL, fullZip: URL) throws -> Int32 {
        var lines: [String] = []
        var failed = false
        func record(_ ok: Bool, _ text: String) {
            lines.append((ok ? "PASS  " : "FAIL  ") + text)
            if !ok { failed = true }
        }
        let info = try UpdaterConfiguration.appInfo(app)
        let manifest = try UpdaterManifest.parse(try Data(contentsOf: manifestFile))
        do {
            try manifest.check(appName: info.name, releaseVersion: info.version)
            record(true, "update description matches \(info.name) \(info.version)")
        } catch {
            record(false, "update description: \(error)")
        }
        record(info.repository != nil, "\(UpdaterConfiguration.repositoryKey) is set (\(info.repository ?? "missing"))")

        // The nested helper.
        let helper = app.appendingPathComponent("Contents/Helpers/JotUpdater")
        let appIdentity = CodeSignature.identity(of: app)
        let helperIdentity = CodeSignature.identity(of: helper)
        record(Files.exists(helper) && CodeSignature.problem(helper, flags: CodeSignature.toolFlags) == nil,
               "helper is signed and valid")
        record(helperIdentity.identifier == info.bundleID + ".updater",
               "helper identifier is \(helperIdentity.identifier ?? "missing")")
        record(helperIdentity.team != nil && helperIdentity.team == appIdentity.team,
               "helper team \(helperIdentity.team ?? "none") matches app team \(appIdentity.team ?? "none")")
        record(hasHardenedRuntime(helper), "helper has the hardened runtime")

        // The update zip, rebuilt into an app as `check` does.
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("jot-verify-\(UUID().uuidString)")
        try Files.makePrivateDirectory(work)
        defer { Files.remove(work) }
        do {
            try Checker.checkFile(zip, against: manifest.updateZip, what: "update zip")
            let rebuilt = try Checker.unpackZip(zip, appFolder: app.lastPathComponent, into: work.appendingPathComponent("zip"))
            try Checker.addModels(manifest.models, from: app, to: rebuilt)
            record(true, "update zip matches its SHA-256, has safe entries and takes the models")
            let evaluation = try Verifier.evaluate(candidate: rebuilt, installed: app, releaseVersion: info.version,
                                                   trustRequirement: CodeSignature.developerIDRequirement,
                                                   requiresNotarization: true)
            for line in evaluation.report.dropLast() {  // the last line is "newer than installed"
                record(line.hasPrefix("PASS"), "update zip: " + line.dropFirst(6))
            }
        } catch {
            record(false, "update zip: \(error)")
        }

        do {
            try Checker.checkFile(fullZip, against: manifest.fullZip, what: "full zip")
            let rebuilt = try Checker.unpackZip(fullZip, appFolder: app.lastPathComponent, into: work.appendingPathComponent("full"))
            record(true, "full zip matches its SHA-256 and has safe entries")
            for model in manifest.models {
                let file = rebuilt.appendingPathComponent("Contents/Resources/Models/\(model.name)")
                record((try? Checker.checkFile(file, against: model, what: model.name)) != nil, "full zip holds \(model.name) as described")
            }
            let evaluation = try Verifier.evaluate(candidate: rebuilt, installed: app, releaseVersion: info.version,
                                                   trustRequirement: CodeSignature.developerIDRequirement,
                                                   requiresNotarization: true)
            for line in evaluation.report.dropLast() {
                record(line.hasPrefix("PASS"), "full zip: " + line.dropFirst(6))
            }
        } catch {
            record(false, "full zip: \(error)")
        }

        for line in lines { say(line) }
        return failed ? 1 : 0
    }

    private static func hasHardenedRuntime(_ url: URL) -> Bool {
        guard let code = try? CodeSignature.staticCode(url) else { return false }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any], let flags = dict[kSecCodeInfoFlags as String] as? NSNumber else { return false }
        return (flags.uint32Value & SecCodeSignatureFlags.runtime.rawValue) != 0
    }
}
