import Foundation
import Observation

/// One of the user's own messages that Jot kept as an example.
struct JotPersonalStyleExample: Identifiable, Equatable {
    let id: String
    let text: String
}

/// What Jot learned, as the Style page shows it.
struct JotPersonalStyleSummary: Equatable {
    /// The plain-English description ("Writes in lowercase, ...").
    var description: String
    /// The emoji the user uses most, most first.
    var topEmojis: [String]
    var messageCount: Int
    var learnedAt: Date
    var examples: [JotPersonalStyleExample]
}

/// "Your texting style" on the Style page. Each case is what the section
/// shows; `learning` carries its one progress line.
enum JotPersonalStyleState: Equatable {
    /// Nothing learned. Jot has not looked at Messages and will not until the
    /// user clicks "Learn my texting style".
    case notLearned
    /// macOS refused to open Messages' database: Jot needs Full Disk Access.
    /// The card says so and offers "Allow access".
    case needsPermission
    /// After "Allow access": System Settings is open at Full Disk Access with
    /// Jot's drag panel beside it, and Jot checks every second whether it can
    /// open the database; learning starts by itself once it can.
    /// `restartSuggested` once the user came back to Jot and it still could
    /// not: macOS may apply the switch only after Jot restarts.
    case waitingForAccess(restartSuggested: Bool)
    case learning(String)
    case learned(JotPersonalStyleSummary)
    /// Learning did not work; the sentence says why.
    case failed(String)
}

/// The Style page's texting-style section talks to the app only through
/// this. `JotPersonalStyleHooks.service` supplies it (the app's controller,
/// or the preview's mock); with none, the section is not shown.
@MainActor
protocol JotPersonalStyleServicing: AnyObject, Observable {
    var state: JotPersonalStyleState { get }
    /// True when a learned style is saved, even while another state shows
    /// (needs permission or failed during an Update), so the section can
    /// offer to go back to it.
    var hasSavedStyle: Bool { get }
    /// Reads the sent messages and learns (also "Update" and "Try again").
    /// The only call that reads Messages' database.
    func learn()
    /// "Allow access" and "Open System Settings": System Settings at Privacy
    /// & Security > Full Disk Access plus the drag panel, then
    /// `waitingForAccess` until Jot can open the database, then `learn()`.
    func allowAccess()
    /// "Restart Jot": quits and reopens Jot, which carries on waiting (or
    /// learns) at launch. For a switch macOS applies only to a fresh copy.
    func restart()
    /// Back to the saved style (or the start) from any other state; stops waiting.
    func showSaved()
    /// The section came on or went off screen; Jot checks for access only
    /// while the section or the drag panel can be seen.
    func setSectionVisible(_ visible: Bool)
    /// Deletes everything Jot kept.
    func forget()
    func removeExample(_ id: JotPersonalStyleExample.ID)
}

@MainActor
enum JotPersonalStyleHooks {
    static var service: (any JotPersonalStyleServicing)?
    /// The preview's `--personal-style learned-examples` opens the examples sheet for a capture.
    static var opensExamples = false
}
