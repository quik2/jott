import Foundation

enum Report {
    struct Result {
        let name: String
        let title: String
        let outcome: Outcome
        let seconds: Double
    }

    /// The table on stdout, and the same as JSON.
    static func print(_ results: [Result], to jsonURL: URL) {
        let width = max(12, results.map(\.name.count).max() ?? 12)
        var lines = ["", "Jott acceptance run, \(ISO8601DateFormatter().string(from: Date()))", ""]
        lines.append("  " + "scenario".padding(toLength: width, withPad: " ", startingAt: 0) + "  result  time")
        for r in results {
            let time = String(format: "%5.1f s", r.seconds)
            lines.append("  " + r.name.padding(toLength: width, withPad: " ", startingAt: 0)
                         + "  " + (r.outcome.passed ? "pass  " : "FAIL  ") + "  " + time)
            for failure in r.outcome.failures { lines.append("      - " + failure) }
            for note in r.outcome.notes { lines.append("      · " + note) }
        }
        let failed = results.filter { !$0.outcome.passed }.count
        lines.append("")
        lines.append(failed == 0 ? "All \(results.count) scenarios passed." : "\(failed) of \(results.count) scenarios failed.")
        Swift.print(lines.joined(separator: "\n"))

        let json = results.map { r -> [String: Any] in
            ["name": r.name, "title": r.title, "passed": r.outcome.passed, "seconds": r.seconds,
             "failures": r.outcome.failures, "notes": r.outcome.notes]
        }
        if let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: jsonURL)
        }
    }
}
