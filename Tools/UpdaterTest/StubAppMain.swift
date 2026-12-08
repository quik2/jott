import Foundation

/// The executable of the stand-in apps in `make updater-test`. It is never
/// the real app: no window, no microphone, no event tap, no Accessibility.
///
/// Info.plist keys, set per test version by Tools/UpdaterTest/run.sh:
///   JotUpdaterTestMarker    the launch marker file to write
///   JotUpdaterTestBehavior  "write-marker": write CFBundleShortVersionString
///                           to the marker and exit (a version that starts);
///                           "no-marker": write nothing and stay running for
///                           60 seconds (a version that never starts)
///
/// With the argument --stand-in it plays the running app that
/// `JotUpdater install --pid` waits for: it sleeps two seconds and exits.
@main
struct StubApp {
    static func main() {
        if CommandLine.arguments.contains("--stand-in") {
            Thread.sleep(forTimeInterval: 2)
            exit(0)
        }
        let info = Bundle.main.infoDictionary ?? [:]
        let behavior = info["JotUpdaterTestBehavior"] as? String ?? "write-marker"
        if behavior == "no-marker" {
            Thread.sleep(forTimeInterval: 60)
            exit(0)
        }
        if let marker = info["JotUpdaterTestMarker"] as? String,
           let version = info["CFBundleShortVersionString"] as? String {
            try? Data((version + "\n").utf8).write(to: URL(fileURLWithPath: marker), options: .atomic)
        }
        exit(0)
    }
}
