import Foundation

enum AppName {
    static let displayName: String =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Jott"
    /// The running bundle's identifier, for log subsystems and queue labels.
    static let bundleIdentifier: String = Bundle.main.bundleIdentifier ?? "jot"
}
