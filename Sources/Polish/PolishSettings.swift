import Foundation

/// The Polish setting and the decisions that follow from it. Pure; the test
/// runner compiles this file (with `Updater/Core/PolishModelCatalog.swift`).
enum PolishMode: String, CaseIterable {
    /// Jot types the rule-cleaned text, exactly as before Polish existed.
    case off
    /// Gemma 4 E4B.
    case on
    /// Gemma 4 12B, on Macs with 32 GB of memory or more.
    case max
}

enum PolishSettings {
    /// UserDefaults key. Missing means `on`: Polish is chosen for new
    /// installs, but does nothing until the user downloads the model.
    static let modeKey = "polish_mode"
    static let defaultMode = PolishMode.on

    static func mode(_ stored: String?) -> PolishMode {
        stored.flatMap(PolishMode.init(rawValue:)) ?? defaultMode
    }

    /// The model a mode uses; nil for Off.
    static func model(for mode: PolishMode) -> PolishModel? {
        switch mode {
        case .off: return nil
        case .on: return PolishModelCatalog.standard
        case .max: return PolishModelCatalog.large
        }
    }

    /// Whether this Mac has the memory the model asks for. A Mac sold as
    /// "32 GB" reports exactly 32 GiB.
    static func hasMemory(for model: PolishModel, physicalMemory: UInt64) -> Bool {
        guard let gigabytes = model.requiredMemoryGB else { return true }
        return physicalMemory >= UInt64(gigabytes) << 30
    }

    /// Free space the download needs: what is left to fetch, plus 2 GB, so a
    /// full model never leaves the disk full. The helper checks the same.
    static let spareBytes: Int64 = 2_000_000_000

    static func enoughSpace(free: Int64, remaining: Int64) -> Bool {
        free >= remaining + spareBytes
    }

    /// The model's two files: the main weights and the MTP draft head.
    static func files(of model: PolishModel, in modelsDirectory: URL) -> (main: URL, draft: URL?)? {
        let folder = model.directory(in: modelsDirectory)
        guard let main = model.files.first(where: { !$0.name.hasPrefix("mtp-") }) else { return nil }
        let draft = model.files.first(where: { $0.name.hasPrefix("mtp-") })
        return (folder.appendingPathComponent(main.name), draft.map { folder.appendingPathComponent($0.name) })
    }

    /// "4.7 GB": decimal gigabytes with one decimal, as Finder counts.
    static func size(_ bytes: Int64) -> String {
        String(format: "%.1f GB", Double(bytes) / 1_000_000_000)
    }

    /// How long a loaded model stays in memory without being used.
    static let idleUnload: TimeInterval = 5 * 60
}
