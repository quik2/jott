import Foundation

/// The Full Disk Access walk-through for "Your texting style", as plain state.
///
/// macOS has no prompt for Full Disk Access and no API to ask whether Jott
/// has it, and it never adds Jott to the list by itself. So after the user
/// clicks "Allow access" Jott opens System Settings at the list, shows a small
/// panel to drag Jott from, and checks every second whether Messages'
/// database opens (`MessagesDatabase.access`, which reads nothing). The
/// moment it does, learning starts. Nothing here touches the file; the
/// controller passes in whether it opened.
///
/// macOS often applies the grant only to a fresh copy of the app. So the
/// start is remembered (`PersonalStyleAccessPending`): a relaunch within
/// `pendingLifetime` carries on, and when the user comes back to Jott and
/// it still cannot open the file, the card offers to restart Jott.
struct PersonalStyleAccessSetup: Equatable {
    enum Phase: Equatable {
        case idle
        /// The user clicked "Allow access" at `since`; Jott is checking.
        case waiting(since: Date)
    }

    /// What the controller does next.
    enum Action: Equatable {
        case none
        /// Open System Settings at Full Disk Access and show the drag panel.
        case openSettings
        /// Access works: close the panel, bring Jott forward and learn.
        case learn
        /// Waited `pendingLifetime` without access: stop checking.
        case stop
    }

    /// At launch, from a remembered start.
    enum Resume: Equatable {
        case nothing
        /// The start is too old (or from the future): forget it.
        case expired
        /// Show the Style page and learn.
        case learn
        /// Show the Style page and keep waiting.
        case wait
    }

    /// How often Jott checks while waiting.
    static let checkInterval: TimeInterval = 1
    /// How long a start counts: across a relaunch, and before checking stops.
    static let pendingLifetime: TimeInterval = 60 * 60

    private(set) var phase: Phase = .idle
    /// The user came back to Jott and access still fails: macOS may need a
    /// fresh copy of Jott, so the card offers "Restart Jott".
    private(set) var restartSuggested = false
    /// Jott stopped being the active app while waiting (System Settings came
    /// forward). Coming back counts only after that, not at launch.
    private(set) var leftJot = false

    var isWaiting: Bool {
        if case .waiting = phase { return true }
        return false
    }

    /// "Allow access". With access already there, learning starts at once.
    mutating func allowAccess(readable: Bool, now: Date) -> Action {
        restartSuggested = false
        leftJot = false
        if readable {
            phase = .idle
            return .learn
        }
        phase = .waiting(since: now)
        return .openSettings
    }

    /// The once-a-second check. Learns only while waiting: Jott never starts
    /// reading because access happened to appear.
    mutating func check(readable: Bool, now: Date) -> Action {
        guard case .waiting(let since) = phase else { return .none }
        if readable {
            finish()
            return .learn
        }
        if now.timeIntervalSince(since) > Self.pendingLifetime {
            finish()
            return .stop
        }
        return .none
    }

    /// Another app came forward while waiting.
    mutating func jotResigned() {
        if isWaiting { leftJot = true }
    }

    /// Jott became the active app again while waiting, usually back from
    /// System Settings. Still no access suggests the switch is on but this
    /// copy of Jott cannot see it yet.
    mutating func returnedToJot(readable: Bool, now: Date) -> Action {
        guard isWaiting else { return .none }
        let action = check(readable: readable, now: now)
        if action == .none, leftJot { restartSuggested = true }
        return action
    }

    /// "Cancel", "Forget", or learning started some other way.
    mutating func cancel() { finish() }

    /// Checking costs one `open` and `close` a second, so it runs only while
    /// the user can see the outcome: the panel is up or the section is on screen.
    func shouldCheck(panelOpen: Bool, sectionVisible: Bool) -> Bool {
        isWaiting && (panelOpen || sectionVisible)
    }

    /// At launch: a start the user made before quitting (or before "Restart
    /// Jott" or System Settings' "Quit & Reopen") carries on.
    static func resume(requestedAt: Date?, now: Date, readable: Bool) -> (setup: Self, resume: Resume) {
        guard let requestedAt else { return (Self(), .nothing) }
        let age = now.timeIntervalSince(requestedAt)
        guard age >= 0, age <= pendingLifetime else { return (Self(), .expired) }
        if readable { return (Self(), .learn) }
        // Waiting from the original start, so the hour is not renewed by relaunching.
        return (Self(phase: .waiting(since: requestedAt)), .wait)
    }

    private mutating func finish() {
        phase = .idle
        restartSuggested = false
        leftJot = false
    }
}

/// The remembered start of the walk-through, so a relaunch can carry on.
/// One date in UserDefaults; nothing about the user's messages.
struct PersonalStyleAccessPending {
    /// Persisted: never rename.
    static let key = "personal_style_access_requested_at"

    let defaults: UserDefaults

    var requestedAt: Date? {
        defaults.object(forKey: Self.key) as? Date
    }

    func remember(_ date: Date) {
        defaults.set(date, forKey: Self.key)
    }

    func clear() {
        defaults.removeObject(forKey: Self.key)
    }
}
