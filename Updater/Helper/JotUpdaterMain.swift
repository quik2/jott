import Darwin
import Foundation

/// The update helper. It ships inside the app at
/// `<App>.app/Contents/Helpers/JotUpdater` and is the only code in the
/// bundle that uses the network; the app itself has none. It has two jobs:
/// updating the app (from GitHub releases) and, when the user clicks
/// Download, fetching Polish's language model (from Hugging Face).
///
///   JotUpdater check             look for, download, verify and stage an update
///   JotUpdater install --pid N   wait for process N (the app) to quit, install, relaunch
///   JotUpdater status            print the status file
///   JotUpdater fetch-model NAME  download, verify and install a Polish model
///                                (PolishModelCatalog) into Models/NAME/; progress
///                                in Models/status.json; SIGTERM cancels (exit 0)
///
/// Release-time commands (local files only, see Tools/release.sh):
///   JotUpdater manifest --app A --zip Z --full-zip F
///   JotUpdater verify-release --app A --manifest M --zip Z --full-zip F
///
/// Exit status: 0 when the run did what was asked or found nothing to do
/// (up to date, updates off); 1 when it failed or refused an update; 64 for
/// a usage error. The reason is in Updates/status.json (Models/status.json
/// for fetch-model) and on stdout. A cancelled fetch-model exits 0.
@main
struct JotUpdaterMain {
    static func main() {
        signal(SIGPIPE, SIG_IGN)
        let arguments = Array(CommandLine.arguments.dropFirst())
        do {
            exit(try run(arguments))
        } catch {
            FileHandle.standardError.write(Data("JotUpdater: \(error)\n".utf8))
            exit(1)
        }
    }

    static func run(_ arguments: [String]) throws -> Int32 {
        guard let command = arguments.first else { return usage() }
        if command == "fetch-model" {
            guard arguments.count == 2, UpdaterNames.isSafeFileName(arguments[1]) else { return usage() }
            return try ModelFetcher.run(name: arguments[1])
        }
        let options = try parseOptions(Array(arguments.dropFirst()))
        switch command {
        case "check":
            guard options.isEmpty else { return usage() }
            return try Checker.run(try UpdaterConfiguration.make())
        case "install":
            guard options.keys.sorted() == ["--pid"], let text = options["--pid"], let pid = Int32(text), pid > 1 else {
                return usage()
            }
            return try Installer.run(try UpdaterConfiguration.make(), pid: pid)
        case "status":
            let configuration = try UpdaterConfiguration.make()
            if let data = try? Data(contentsOf: configuration.statusFile) { FileHandle.standardOutput.write(data) }
            return 0
        case "manifest":
            guard let app = options["--app"], let zip = options["--zip"], let full = options["--full-zip"],
                  options.count == 3 else { return usage() }
            return try ReleaseTools.manifest(app: URL(fileURLWithPath: app), zip: URL(fileURLWithPath: zip),
                                             fullZip: URL(fileURLWithPath: full))
        case "verify-release":
            guard let app = options["--app"], let manifest = options["--manifest"], let zip = options["--zip"],
                  let full = options["--full-zip"], options.count == 4 else { return usage() }
            return try ReleaseTools.verifyRelease(app: URL(fileURLWithPath: app), manifestFile: URL(fileURLWithPath: manifest),
                                                  zip: URL(fileURLWithPath: zip), fullZip: URL(fileURLWithPath: full))
        default:
            return usage()
        }
    }

    private static func parseOptions(_ arguments: [String]) throws -> [String: String] {
        var options: [String: String] = [:]
        var index = 0
        while index < arguments.count {
            let key = arguments[index]
            guard key.hasPrefix("--"), index + 1 < arguments.count, options[key] == nil else {
                throw UpdaterError("Unexpected argument \(key).")
            }
            options[key] = arguments[index + 1]
            index += 2
        }
        return options
    }

    private static func usage() -> Int32 {
        FileHandle.standardError.write(Data("""
            usage: JotUpdater check
                   JotUpdater install --pid <app pid>
                   JotUpdater status
                   JotUpdater fetch-model <model name>
                   JotUpdater manifest --app <App.app> --zip <zip> --full-zip <zip>
                   JotUpdater verify-release --app <App.app> --manifest <json> --zip <zip> --full-zip <zip>

            """.utf8))
        return 64
    }
}
