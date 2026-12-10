import AppKit
import Foundation

/// Everything the run changes on this Mac, and putting it back: other Jott
/// copies and another dictation app known to listen to fn are quit (and
/// reopened at the end), the sound output is muted (nothing may be heard),
/// and the app's data folder and settings are set aside so the test starts
/// empty and never touches the user's history.
/// `end()` restores all of it; it runs on every way out, signals included.
final class Session: @unchecked Sendable {
    let bundleID: String
    let acceptanceApp: URL
    private let fm = FileManager.default
    private var relaunch: [URL] = []
    private var reopenOther: URL?
    private var wasMuted: Bool?
    /// The clipboard as it was before the run (some scenarios write it).
    private var savedClipboard: [[NSPasteboard.PasteboardType: Data]]?
    private var ended = false
    private let lock = NSLock()

    init(acceptanceApp: URL) {
        self.acceptanceApp = acceptanceApp
        let info = NSDictionary(contentsOf: acceptanceApp.appendingPathComponent("Contents/Info.plist"))
        bundleID = info?["CFBundleIdentifier"] as? String ?? "jot"
        dataFolder = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/\(info?["CFBundleName"] as? String ?? "Jott")", isDirectory: true)
        savedFolder = dataFolder.deletingLastPathComponent()
            .appendingPathComponent(dataFolder.lastPathComponent + ".acceptance-saved", isDirectory: true)
    }

    let dataFolder: URL
    /// Where the user's data waits during a run. If a run is killed before
    /// it restores, the next run puts this back first.
    let savedFolder: URL

    // MARK: Begin

    func begin() throws {
        if fm.fileExists(atPath: savedFolder.path) {
            log("A previous run did not finish; putting its saved data back first.")
            try restoreData()
        }
        quitOthers()
        mute()
        savedClipboard = (NSPasteboard.general.pasteboardItems ?? []).map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { type in item.data(forType: type).map { (type, $0) } })
        }
        try setDataAside()
        seedSettings()
    }

    private func quitOthers() {
        for app in NSWorkspace.shared.runningApplications {
            if app.bundleIdentifier == bundleID {
                if let url = app.bundleURL, url.standardizedFileURL != acceptanceApp.standardizedFileURL {
                    relaunch.append(url)
                }
                quit(app)
            } else if Self.otherFnListeners.contains(where: { (app.bundleIdentifier ?? "").lowercased().contains($0) }) {
                reopenOther = app.bundleURL
                quit(app)
            }
        }
    }

    /// Bundle identifier fragments of other apps on this Mac that also react
    /// to the dictation key; one running during the run would hear the
    /// synthetic presses too, so it is quit for the run and reopened after.
    /// Set by `ACCEPTANCE_QUIT_APPS` (comma-separated), e.g. in `local.mk`.
    static let otherFnListeners: [String] = (ProcessInfo.processInfo.environment["JOT_ACCEPTANCE_QUIT_APPS"] ?? "")
        .split(separator: ",")
        .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        .filter { !$0.isEmpty }

    private func quit(_ app: NSRunningApplication) {
        app.terminate()
        let deadline = Date().addingTimeInterval(10)
        while !app.isTerminated && Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        if !app.isTerminated {
            app.forceTerminate()
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    private func mute() {
        wasMuted = Self.osascript("output muted of (get volume settings)")?.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
        _ = Self.osascript("set volume output muted true")
    }

    private func setDataAside() throws {
        try fm.createDirectory(at: savedFolder, withIntermediateDirectories: true)
        if fm.fileExists(atPath: dataFolder.path) {
            try fm.moveItem(at: dataFolder, to: savedFolder.appendingPathComponent("AppSupport"))
        }
        let plist = savedFolder.appendingPathComponent("defaults.plist")
        if Self.run("/usr/bin/defaults", ["export", bundleID, plist.path]) != 0 {
            try? fm.removeItem(at: plist)
        }
        _ = Self.run("/usr/bin/defaults", ["delete", bundleID])
        try "saved by the acceptance runner".write(to: savedFolder.appendingPathComponent("IN-USE"),
                                                   atomically: true, encoding: .utf8)
    }

    /// The test starts as a set-up app with every other setting at its default.
    private func seedSettings() {
        _ = Self.run("/usr/bin/defaults", ["write", bundleID, "hasCompletedSetup", "-bool", "true"])
    }

    // MARK: The app under test

    func launchApp(link: AppLink) throws {
        let mark = link.mark()
        guard Self.run("/usr/bin/open", ["-g", "-n", acceptanceApp.path]) == 0 else {
            throw AppLink.CommandError(description: "could not open \(acceptanceApp.path)")
        }
        guard link.waitFor("app_launched", since: mark, timeout: 20) != nil else {
            throw AppLink.CommandError(description: "the acceptance app did not start (no app_launched event)")
        }
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            if let ping = try? link.command("ping", timeout: 3), (ping["engine"] as? String) == "ready",
               ping["hotkeys"] as? Bool == true {
                guard ping["accessibility"] as? Bool == true else {
                    throw AppLink.CommandError(description: "the acceptance app has no Accessibility permission")
                }
                return
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        throw AppLink.CommandError(description: "the speech model or the shortcuts never became ready")
    }

    func quitApp() {
        for app in NSWorkspace.shared.runningApplications where app.bundleIdentifier == bundleID {
            quit(app)
        }
    }

    // MARK: End

    /// Puts everything back. Safe to call more than once and from a signal handler's queue.
    func end() {
        lock.lock()
        if ended { lock.unlock(); return }
        ended = true
        lock.unlock()
        Input.shared.releaseAll()
        quitApp()
        for app in NSWorkspace.shared.runningApplications where app.bundleIdentifier == bundleID + ".acceptance-other" {
            app.terminate()
        }
        do { try restoreData() } catch { log("Could not restore the app's data: \(error)") }
        if let savedClipboard {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            let items = savedClipboard.map { entries -> NSPasteboardItem in
                let item = NSPasteboardItem()
                for (type, data) in entries { item.setData(data, forType: type) }
                return item
            }
            if !items.isEmpty { pasteboard.writeObjects(items) }
        }
        removeAcceptanceApp()
        if let wasMuted { _ = Self.osascript("set volume output muted \(wasMuted ? "true" : "false")") }
        for url in relaunch { _ = Self.run("/usr/bin/open", ["-g", url.path]) }
        if let reopenOther { _ = Self.run("/usr/bin/open", ["-g", reopenOther.path]) }
    }

    /// The acceptance app has the real bundle ID, so Launch Services could
    /// open it when something asks for Jott. Unregister and delete it, then
    /// say where the bundle ID resolves now.
    func removeAcceptanceApp() {
        let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        Self.run(lsregister, ["-u", acceptanceApp.path])
        try? fm.removeItem(at: acceptanceApp)
        Self.printWhereIs(bundleID)
    }

    static func printWhereIs(_ bundleID: String) {
        let path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path ?? "(not found)"
        log("\(bundleID) resolves to \(path)")
    }

    private func restoreData() throws {
        guard fm.fileExists(atPath: savedFolder.path) else { return }
        let saved = savedFolder.appendingPathComponent("AppSupport")
        try? fm.removeItem(at: dataFolder)
        if fm.fileExists(atPath: saved.path) {
            try fm.moveItem(at: saved, to: dataFolder)
        }
        _ = Self.run("/usr/bin/defaults", ["delete", bundleID])
        let plist = savedFolder.appendingPathComponent("defaults.plist")
        if fm.fileExists(atPath: plist.path) {
            _ = Self.run("/usr/bin/defaults", ["import", bundleID, plist.path])
        }
        try fm.removeItem(at: savedFolder)
    }

    // MARK: Helpers

    @discardableResult
    static func run(_ tool: String, _ arguments: [String], output: UnsafeMutablePointer<String>? = nil) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do { try process.run() } catch { return -1 }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        output?.pointee = String(data: data, encoding: .utf8) ?? ""
        return process.terminationStatus
    }

    static func osascript(_ script: String) -> String? {
        var out = ""
        guard run("/usr/bin/osascript", ["-e", script], output: &out) == 0 else { return nil }
        return out
    }
}

func log(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}
