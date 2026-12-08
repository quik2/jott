import Darwin
import Foundation

/// Collects the facts `UpdaterDecision.decide` judges (design D), and checks
/// whether the helper may replace the app where it is installed.
enum Verifier {
    struct Evaluation {
        let facts: UpdaterFacts
        let verdict: UpdaterVerdict
        let gatekeeperDetail: String

        /// One line per check, in the order of the design, for `verify-release`.
        var report: [String] {
            func line(_ ok: Bool, _ text: String) -> String { (ok ? "PASS  " : "FAIL  ") + text }
            let f = facts
            return [
                line(f.installedIsTrusted, "installed app is signed with a Developer ID (4)"),
                line(f.candidateBundleID == f.installedBundleID, "bundle identifier is \(f.installedBundleID) (1)"),
                line(f.signatureProblem == nil, "signature is valid: strict, deep, all architectures (2)"
                    + (f.signatureProblem.map { ": \($0)" } ?? "")),
                line(f.satisfiesInstalledRequirement, "satisfies the installed app's designated requirement (3)"),
                line(f.gatekeeperAccepts, "Gatekeeper accepts it as notarized (5): \(gatekeeperDetail)"),
                line(f.candidateVersion.map { $0 == f.releaseVersion && $0.text == f.releaseVersion.text } ?? false,
                     "app version \(f.candidateVersion?.text ?? "?") matches release \(f.releaseVersion.text) (6)"),
                line(f.candidateVersion.map { $0 > f.installedVersion } ?? false,
                     "newer than installed \(f.installedVersion.text) (6)"),
            ]
        }
    }

    static func evaluate(candidate: URL, installed: URL, releaseVersion: UpdaterVersion,
                         trustRequirement: String, requiresNotarization: Bool) throws -> Evaluation {
        let installedInfo = try UpdaterConfiguration.appInfo(installed)
        let candidateInfo = try? UpdaterConfiguration.appInfo(candidate)
        let trust = try CodeSignature.requirement(trustRequirement)
        let installedIsTrusted = CodeSignature.problem(installed, requirement: trust) == nil
        let designated = try CodeSignature.designatedRequirement(of: installed)
        let signatureProblem = CodeSignature.problem(candidate)
        let satisfies = signatureProblem == nil && CodeSignature.problem(candidate, requirement: designated) == nil
        var gatekeeper = (accepted: true, detail: "not required in this build")
        if requiresNotarization { gatekeeper = CodeSignature.gatekeeperAcceptsNotarized(candidate) }
        let facts = UpdaterFacts(
            installedIsTrusted: installedIsTrusted,
            installedBundleID: installedInfo.bundleID,
            installedVersion: installedInfo.version,
            releaseVersion: releaseVersion,
            candidateBundleID: candidateInfo?.bundleID,
            candidateVersion: candidateInfo?.version,
            candidateMinimumSystem: candidateInfo?.minimumSystem,
            currentSystem: UpdaterConfiguration.currentSystem,
            signatureProblem: signatureProblem,
            satisfiesInstalledRequirement: satisfies,
            gatekeeperAccepts: gatekeeper.accepted)
        return Evaluation(facts: facts, verdict: UpdaterDecision.decide(facts), gatekeeperDetail: gatekeeper.detail)
    }

    /// nil if the helper can replace `app` in place; otherwise why not, in
    /// words the app can show.
    static func installLocationProblem(_ app: URL) -> String? {
        let path = app.path
        if path.contains("/AppTranslocation/") {
            return "macOS is running the app from a temporary copy. Move it to the Applications folder to get updates."
        }
        var volume = statfs()
        if statfs(path, &volume) == 0, (volume.f_flags & UInt32(MNT_RDONLY)) != 0 {
            return "The app is on a read-only volume."
        }
        let parent = app.deletingLastPathComponent().path
        guard access(parent, W_OK) == 0, access(path, W_OK) == 0 else {
            return "You do not have permission to replace the app in \(app.deletingLastPathComponent().lastPathComponent)."
        }
        return nil
    }
}
