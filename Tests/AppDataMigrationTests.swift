import Foundation

/// Jot's data folder becomes Jott's (Sources/AppDataMigration.swift), in a
/// temporary folder standing in for Application Support.
enum AppDataMigrationTests {
    static func run() {
        names()
        movesTheOldFolder()
        nothingToMove()
        neverOverwrites()
        nothingForAFile()
    }

    private static let fm = FileManager.default

    private static func temporaryBase() -> URL {
        let base = fm.temporaryDirectory.appendingPathComponent("JotTests.AppDataMigration.\(UUID().uuidString)",
                                                                isDirectory: true)
        try! fm.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private static func write(_ text: String, to url: URL) {
        try! fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data(text.utf8).write(to: url)
    }

    private static func read(_ url: URL) -> String? {
        (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func names() {
        TestSupport.expectEqual(AppDataMigration.previousFolderName(for: "Jott"), "Jot")
        // Other builds never take Jot's data: the old name itself, previews, renamed builds.
        TestSupport.expectEqual(AppDataMigration.previousFolderName(for: "Jot"), nil)
        TestSupport.expectEqual(AppDataMigration.previousFolderName(for: "Jott Pill Preview"), nil)
        TestSupport.expectEqual(AppDataMigration.previousFolderName(for: "jott"), nil)
        TestSupport.expectEqual(AppDataMigration.previousFolderName(for: "Other"), nil)
    }

    /// Everything inside comes along, nested folders included, and the old name is gone.
    private static func movesTheOldFolder() {
        let base = temporaryBase()
        defer { try? fm.removeItem(at: base) }
        let old = base.appendingPathComponent("Jot", isDirectory: true)
        write("history", to: old.appendingPathComponent("PipelineHistory.sqlite"))
        write("style", to: old.appendingPathComponent("Style/style.json"))
        write("weights", to: old.appendingPathComponent("Models/gemma-4-e4b/model.gguf"))
        write("ready", to: old.appendingPathComponent("Updates/status.json"))

        TestSupport.expectEqual(AppDataMigration.moveFolder(in: base, from: "Jot", to: "Jott", fileManager: fm), .moved)
        let new = base.appendingPathComponent("Jott", isDirectory: true)
        TestSupport.expect(!fm.fileExists(atPath: old.path), "the old folder is gone")
        TestSupport.expectEqual(read(new.appendingPathComponent("PipelineHistory.sqlite")), "history")
        TestSupport.expectEqual(read(new.appendingPathComponent("Style/style.json")), "style")
        TestSupport.expectEqual(read(new.appendingPathComponent("Models/gemma-4-e4b/model.gguf")), "weights")
        TestSupport.expectEqual(read(new.appendingPathComponent("Updates/status.json")), "ready")

        // The next launch finds nothing to do.
        TestSupport.expectEqual(AppDataMigration.moveFolder(in: base, from: "Jot", to: "Jott", fileManager: fm), .nothingToMove)
        TestSupport.expectEqual(read(new.appendingPathComponent("Style/style.json")), "style")
    }

    /// A new install: no old folder, and no new one is made.
    private static func nothingToMove() {
        let base = temporaryBase()
        defer { try? fm.removeItem(at: base) }
        TestSupport.expectEqual(AppDataMigration.moveFolder(in: base, from: "Jot", to: "Jott", fileManager: fm), .nothingToMove)
        TestSupport.expect(!fm.fileExists(atPath: base.appendingPathComponent("Jott").path), "no folder is created")
    }

    /// When the new folder already exists, neither is touched.
    private static func neverOverwrites() {
        let base = temporaryBase()
        defer { try? fm.removeItem(at: base) }
        let old = base.appendingPathComponent("Jot", isDirectory: true)
        let new = base.appendingPathComponent("Jott", isDirectory: true)
        write("old style", to: old.appendingPathComponent("Style/style.json"))
        write("new style", to: new.appendingPathComponent("Style/style.json"))

        TestSupport.expectEqual(AppDataMigration.moveFolder(in: base, from: "Jot", to: "Jott", fileManager: fm), .bothExist)
        TestSupport.expectEqual(read(old.appendingPathComponent("Style/style.json")), "old style")
        TestSupport.expectEqual(read(new.appendingPathComponent("Style/style.json")), "new style")

        // An empty new folder still counts: nothing is merged.
        try! fm.removeItem(at: new)
        try! fm.createDirectory(at: new, withIntermediateDirectories: true)
        TestSupport.expectEqual(AppDataMigration.moveFolder(in: base, from: "Jot", to: "Jott", fileManager: fm), .bothExist)
        TestSupport.expectEqual(read(old.appendingPathComponent("Style/style.json")), "old style")

        // Nor is a dangling link in the new folder's place.
        try! fm.removeItem(at: new)
        try! fm.createSymbolicLink(atPath: new.path, withDestinationPath: base.appendingPathComponent("missing").path)
        TestSupport.expectEqual(AppDataMigration.moveFolder(in: base, from: "Jot", to: "Jott", fileManager: fm), .bothExist)
        TestSupport.expectEqual(read(old.appendingPathComponent("Style/style.json")), "old style")
    }

    /// A file called Jot is not the app's folder.
    private static func nothingForAFile() {
        let base = temporaryBase()
        defer { try? fm.removeItem(at: base) }
        write("not a folder", to: base.appendingPathComponent("Jot"))
        TestSupport.expectEqual(AppDataMigration.moveFolder(in: base, from: "Jot", to: "Jott", fileManager: fm), .nothingToMove)
        TestSupport.expect(!fm.fileExists(atPath: base.appendingPathComponent("Jott").path), "nothing moved")
    }
}
