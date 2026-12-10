import AppKit
import Foundation

/// `make acceptance`: drives the acceptance build of Jott with synthetic key
/// presses and clicks into this process's own window, and checks what comes
/// out (the pasted text, the app's event log, its history).
///
///   JotAcceptanceRunner --app build/acceptance/Jott.app --source <repo> [--only a,b]
///   JotAcceptanceRunner --accuracy --source <repo>     (offline word error rate)
///
/// Prints a pass/fail table and exits 1 if anything failed. Results also go
/// to build/acceptance/results.json.
@main
@MainActor
enum RunnerMain {
    static var session: Session?

    static func main() {
        var appPath: String?
        var sourcePath = FileManager.default.currentDirectoryPath
        var only: Set<String>?
        var accuracy = false
        var args = Array(CommandLine.arguments.dropFirst())
        while !args.isEmpty {
            let arg = args.removeFirst()
            switch arg {
            case "--app": appPath = args.isEmpty ? nil : args.removeFirst()
            case "--source": sourcePath = args.isEmpty ? sourcePath : args.removeFirst()
            case "--only": only = Set((args.isEmpty ? "" : args.removeFirst()).split(separator: ",").map(String.init))
            case "--accuracy": accuracy = true
            case "--other-window":
                OtherWindow.run(output: URL(fileURLWithPath: args.isEmpty ? "/dev/null" : args.removeFirst()))
            case "--where-is":
                Session.printWhereIs(args.isEmpty ? "jot" : args.removeFirst())
                exit(0)
            default:
                log("unknown argument \(arg)")
                exit(64)
            }
        }
        let source = URL(fileURLWithPath: sourcePath, isDirectory: true)
        let work = source.appendingPathComponent("build/acceptance/work", isDirectory: true)
        let fixtures = Fixtures(folder: work.appendingPathComponent("fixtures", isDirectory: true))

        if accuracy {
            exit(Accuracy.run(source: source, fixtures: fixtures))
        }

        guard let appPath else {
            log("usage: JotAcceptanceRunner --app <Jott.app> [--source <repo>] [--only names]")
            exit(64)
        }
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
            log("This process may not post key events (Accessibility). Run it from a terminal that has that permission.")
            exit(1)
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        installMenu()
        Target.shared = PasteTarget()

        let session = Session(acceptanceApp: URL(fileURLWithPath: appPath))
        self.session = session
        installSignalHandlers(session)
        atexit { Input.shared.releaseAll() }

        let link = AppLink(directory: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("jot-acceptance"))
        let scenarios = Scenarios.all.filter { only?.contains($0.name) ?? true }

        Thread.detachNewThread {
            var status: Int32 = 1
            do {
                try Scenarios.makeFixtures(fixtures)
                link.reset()
                try session.begin()
                try session.launchApp(link: link)
                let context = Context(link: link, fixtures: fixtures)
                let results = runAll(scenarios, context: context)
                Report.print(results, to: source.appendingPathComponent("build/acceptance/results.json"))
                status = results.allSatisfy(\.outcome.passed) ? 0 : 1
            } catch {
                log("The run stopped: \(error)")
            }
            session.end()
            Input.shared.releaseAll()
            DispatchQueue.main.async { exit(status) }
        }
        app.run()
    }

    nonisolated static func runAll(_ scenarios: [Scenario], context: Context) -> [Report.Result] {
        var results: [Report.Result] = []
        for scenario in scenarios {
            log("▸ \(scenario.name): \(scenario.title)")
            let start = Date()
            var outcome: Outcome
            do {
                outcome = try scenario.run(context)
            } catch {
                outcome = Outcome()
                outcome.failures.append("stopped: \(error)")
            }
            Input.shared.releaseAll()
            let result = Report.Result(name: scenario.name, title: scenario.title, outcome: outcome,
                                       seconds: Date().timeIntervalSince(start))
            log("  \(outcome.passed ? "pass" : "FAIL")\(outcome.failures.map { "\n    - \($0)" }.joined())\(outcome.notes.map { "\n    · \($0)" }.joined())")
            results.append(result)
        }
        return results
    }

    /// A main menu with Edit > Paste, so ⌘V reaches the text view.
    static func installMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        NSApp.mainMenu = main
    }

    /// Ctrl-C, kill and hang-up still let go of fn and put everything back.
    static func installSignalHandlers(_ session: Session) {
        let queue = DispatchQueue(label: "signals")
        for sig in [SIGINT, SIGTERM, SIGHUP, SIGQUIT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: queue)
            source.setEventHandler {
                Input.shared.releaseAll()
                log("Signal \(sig): restoring and stopping.")
                session.end()
                Input.shared.releaseAll()
                exit(2)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    static var signalSources: [DispatchSourceSignal] = []
}
