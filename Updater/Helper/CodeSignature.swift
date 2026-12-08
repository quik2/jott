import Foundation
import Security

/// Code-signing checks through the Security framework, and Gatekeeper
/// through `/usr/sbin/spctl`.
enum CodeSignature {
    /// What the installed app must satisfy before the helper does anything:
    /// signed by Apple's Developer ID chain with a Developer ID Application
    /// certificate (the intermediate's 6.2.6 marker and the leaf's 6.1.13
    /// marker). Development and ad-hoc builds fail it.
    static let developerIDRequirement =
        "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"

    /// Strict validation of every architecture and all nested code, refusing
    /// symbolic links that point outside the bundle; what Gatekeeper uses.
    static let strictFlags = SecCSFlags(rawValue:
        kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate
            | kSecCSRestrictSymlinks | kSecCSRestrictToAppLike)

    /// The same for a bare executable such as the helper, which is not app-like.
    static let toolFlags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)

    static func staticCode(_ url: URL) throws -> SecStaticCode {
        var code: SecStaticCode?
        let status = SecStaticCodeCreateWithPath(url as CFURL, [], &code)
        guard status == errSecSuccess, let code else {
            throw UpdaterError("Could not read the code signature of \(url.lastPathComponent) (\(status)).")
        }
        return code
    }

    static func requirement(_ text: String) throws -> SecRequirement {
        var requirement: SecRequirement?
        let status = SecRequirementCreateWithString(text as CFString, [], &requirement)
        guard status == errSecSuccess, let requirement else { throw UpdaterError("Invalid code requirement (\(status)).") }
        return requirement
    }

    /// nil if the bundle's signature is valid under `strictFlags` (and, when
    /// given, satisfies `requirement`); otherwise a short reason.
    static func problem(_ url: URL, requirement: SecRequirement? = nil, flags: SecCSFlags = strictFlags) -> String? {
        do {
            let code = try staticCode(url)
            var error: Unmanaged<CFError>?
            let status = SecStaticCodeCheckValidityWithErrors(code, flags, requirement, &error)
            guard status == errSecSuccess else {
                let detail = (error?.takeRetainedValue()).map { CFErrorCopyDescription($0) as String } ?? "error \(status)"
                return Self.message(for: status, detail: detail)
            }
            return nil
        } catch {
            return "\(error)"
        }
    }

    /// The designated requirement of a signed bundle: for a Developer ID app,
    /// "this identifier, signed by this team through Developer ID".
    static func designatedRequirement(of url: URL) throws -> SecRequirement {
        var requirement: SecRequirement?
        let status = SecCodeCopyDesignatedRequirement(try staticCode(url), [], &requirement)
        guard status == errSecSuccess, let requirement else {
            throw UpdaterError("The installed app has no designated requirement (\(status)).")
        }
        return requirement
    }

    /// Signing identifier and team identifier, for reports.
    static func identity(of url: URL) -> (identifier: String?, team: String?) {
        guard let code = try? staticCode(url) else { return (nil, nil) }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return (nil, nil) }
        return (dict[kSecCodeInfoIdentifier as String] as? String, dict[kSecCodeInfoTeamIdentifier as String] as? String)
    }

    /// Gatekeeper's verdict for running the app: accepted, and the source is
    /// "Notarized Developer ID". A stapled ticket answers without the network.
    static func gatekeeperAcceptsNotarized(_ url: URL) -> (accepted: Bool, detail: String) {
        guard let result = try? SystemTool.run("/usr/sbin/spctl", ["--assess", "--type", "execute", "--verbose=2", url.path],
                                               timeout: 120) else {
            return (false, "spctl did not run")
        }
        let text = result.output + result.errorOutput
        let lines = text.split(separator: "\n").map(String.init)
        let source = lines.first { $0.hasPrefix("source=") } ?? lines.first.map { $0.replacingOccurrences(of: url.path + ": ", with: "") } ?? "no answer"
        return (result.succeeded && source == "source=Notarized Developer ID", source)
    }

    private static func message(for status: OSStatus, detail: String) -> String {
        switch status {
        case errSecCSUnsigned: return "it is not signed."
        case errSecCSSignatureFailed, errSecCSSignatureInvalid: return "the signature does not match the contents."
        case errSecCSResourcesInvalid, errSecCSResourcesNotFound, errSecCSResourcesNotSealed:
            return "a file in the bundle is missing, added or changed."
        case errSecCSReqFailed: return "it does not satisfy the required signer."
        default: return detail
        }
    }
}
