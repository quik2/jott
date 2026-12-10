import AppKit
import Foundation
import Observation

/// The Style page's "Your texting style", over `PersonalStyleLibrary`.
/// Messages' database is read only from `learn()`, which runs when the user
/// clicks "Learn my texting style", "Update" or "Try again", or once Full
/// Disk Access works after the user clicked "Allow access". While waiting for
/// that, the file is only opened and closed once a second to see whether
/// macOS allows it (`MessagesDatabase.access`, reads nothing).
/// Nothing is logged: not the messages, not even their number.
@MainActor
@Observable
final class PersonalStyleController: JotPersonalStyleServicing {
    static let shared = PersonalStyleController(library: .shared)

    private(set) var state: JotPersonalStyleState
    private(set) var hasSavedStyle: Bool

    @ObservationIgnored private let library: PersonalStyleLibrary
    @ObservationIgnored private var learning: Task<Void, Never>?
    /// Bumped by each learn and by Forget, so a learn that Forget overtook is dropped.
    @ObservationIgnored private var generation = 0

    // The Full Disk Access walk-through (`PersonalStyleAccessSetup`).
    @ObservationIgnored private var access = PersonalStyleAccessSetup()
    @ObservationIgnored private let pending: PersonalStyleAccessPending
    @ObservationIgnored private var sectionVisible = false
    @ObservationIgnored private var checkTimer: Timer?
    @ObservationIgnored private var activationObservers: [NSObjectProtocol] = []
    /// Shows the main window on the Writing page and brings Jott forward. Set by the app delegate.
    @ObservationIgnored var showStylePage: (() -> Void)?

    /// Privacy & Security > Full Disk Access.
    static let fullDiskAccessURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    /// Reads only Jott's own saved style, never Messages.
    init(library: PersonalStyleLibrary, defaults: UserDefaults = .standard) {
        self.library = library
        pending = PersonalStyleAccessPending(defaults: defaults)
        let profile = library.current
        hasSavedStyle = profile != nil
        state = profile.map { .learned(Self.summary($0)) } ?? .notLearned
    }

    func learn() {
        guard learning == nil else { return }
        // Any learn ends a Full Disk Access walk-through: no more checks or
        // panel. The remembered start stays until learning ends, so System
        // Settings' "Quit & Reopen" in the middle of it learns again at launch.
        endAccessSetup(forgettingStart: false)
        switch MessagesDatabase.access() {
        case .noPermission:
            pending.clear()
            state = .needsPermission
            return
        case .missing:
            pending.clear()
            state = .failed("There are no Messages conversations on this Mac to learn from.")
            return
        case .failed:
            pending.clear()
            state = .failed("Jott couldn\u{2019}t open your messages.")
            return
        case .readable:
            break
        }
        state = .learning("Reading your sent messages\u{2026}")
        let library = self.library
        generation += 1
        let generation = self.generation
        learning = Task {
            let outcome = await Task.detached(priority: .userInitiated) { [self] in
                Self.run(library: library) { rows in
                    Task { @MainActor in self.reading(rows) }
                }
            }.value
            finish(outcome, generation: generation)
        }
    }

    func showSaved() {
        guard learning == nil else { return }
        endAccessSetup()
        state = library.current.map { .learned(Self.summary($0)) } ?? .notLearned
    }

    func forget() {
        endAccessSetup()
        generation += 1
        learning = nil
        do {
            try library.store.forget()
            library.replace(with: nil)
            hasSavedStyle = false
            state = .notLearned
        } catch {
            state = .failed("Jott couldn\u{2019}t delete its summary. Try again.")
        }
    }

    func removeExample(_ id: JotPersonalStyleExample.ID) {
        guard var profile = library.current else { return }
        profile.examples.removeAll { $0.id == id }
        try? library.store.save(profile)
        library.replace(with: profile)
        state = .learned(Self.summary(profile))
    }

    // MARK: - Full Disk Access

    func allowAccess() {
        guard learning == nil else { return }
        switch access.allowAccess(readable: canRead, now: Date()) {
        case .learn:
            learn()
        case .openSettings:
            pending.remember(Date())
            NSWorkspace.shared.open(Self.fullDiskAccessURL)
            JotAccessHelperPanel.shared.show { [weak self] in self?.updateChecking() }
            showWaiting()
        case .none, .stop:
            break
        }
    }

    func restart() {
        // The remembered start survives the restart; `resumeAtLaunch` carries on.
        guard access.isWaiting, Self.relaunchAfterQuit() else { return }
        NSApp.terminate(nil)
    }

    func setSectionVisible(_ visible: Bool) {
        sectionVisible = visible
        updateChecking()
    }

    /// At launch: if the user started the walk-through within the hour (and
    /// then quit, restarted Jott or used System Settings' "Quit & Reopen"),
    /// show the Style page and learn, or keep waiting.
    func resumeAtLaunch() {
        let (setup, resume) = PersonalStyleAccessSetup.resume(
            requestedAt: pending.requestedAt, now: Date(), readable: canRead)
        access = setup
        switch resume {
        case .nothing:
            return
        case .expired:
            pending.clear()
        case .learn:
            showStylePage?()
            learn()
        case .wait:
            showWaiting()
            showStylePage?()
        }
    }

    private var canRead: Bool { MessagesDatabase.access() == .readable }

    private func check() {
        apply(access.check(readable: canRead, now: Date()))
    }

    private func returnedToJot() {
        apply(access.returnedToJot(readable: canRead, now: Date()))
        if access.isWaiting { showWaiting() }
    }

    private func apply(_ action: PersonalStyleAccessSetup.Action) {
        switch action {
        case .learn:
            JotAccessHelperPanel.shared.close()
            showStylePage?()
            learn()
        case .stop:
            endAccessSetup()
            state = .needsPermission
        case .none, .openSettings:
            break
        }
    }

    private func showWaiting() {
        state = .waitingForAccess(restartSuggested: access.restartSuggested)
        updateChecking()
    }

    /// Stops waiting: no panel, no checks, and (unless learning is starting)
    /// nothing remembered.
    private func endAccessSetup(forgettingStart: Bool = true) {
        access.cancel()
        if forgettingStart { pending.clear() }
        JotAccessHelperPanel.shared.close()
        updateChecking()
    }

    /// Checks once a second while waiting and the panel or the section can be
    /// seen; listens for Jott coming back to the front while waiting.
    private func updateChecking() {
        let shouldCheck = access.shouldCheck(panelOpen: JotAccessHelperPanel.shared.isVisible,
                                             sectionVisible: sectionVisible)
        if shouldCheck, checkTimer == nil {
            let timer = Timer(timeInterval: PersonalStyleAccessSetup.checkInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.check() }
            }
            timer.tolerance = 0.2
            RunLoop.main.add(timer, forMode: .common)
            checkTimer = timer
        } else if !shouldCheck {
            checkTimer?.invalidate()
            checkTimer = nil
        }
        if access.isWaiting, activationObservers.isEmpty {
            let center = NotificationCenter.default
            activationObservers = [
                center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.access.jotResigned() }
                },
                center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.returnedToJot() }
                },
            ]
        } else if !access.isWaiting, !activationObservers.isEmpty {
            activationObservers.forEach(NotificationCenter.default.removeObserver)
            activationObservers = []
        }
    }

    /// Starts a small shell that waits for this copy of Jott to quit (for at
    /// most 20 s, in case the quit is cancelled) and then opens it again.
    private static func relaunchAfterQuit() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            "i=0; while /bin/kill -0 \"$1\" 2>/dev/null; do i=$((i+1)); [ $i -gt 100 ] && exit 0; sleep 0.2; done; exec /usr/bin/open \"$2\"",
            "sh", String(getpid()), Bundle.main.bundlePath,
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            return true
        } catch {
            return false
        }
    }

    // MARK: - Learning

    private enum Outcome: Sendable {
        case learned(PersonalStyleProfile)
        case failed(String)
    }

    private func reading(_ rows: Int) {
        guard case .learning = state else { return }
        state = .learning("Reading your sent messages\u{2026} \(rows.formatted()) so far")
    }

    /// Saves what was learned, unless the user chose Forget meanwhile.
    private func finish(_ outcome: Outcome, generation: Int) {
        guard generation == self.generation else { return }
        learning = nil
        pending.clear()
        switch outcome {
        case .learned(let profile):
            do {
                try library.store.save(profile)
            } catch {
                state = .failed("Jott couldn\u{2019}t save what it learned.")
                return
            }
            library.replace(with: profile)
            hasSavedStyle = true
            state = .learned(Self.summary(profile))
        case .failed(let message):
            state = .failed(message)
        }
    }

    /// Off the main thread: read and learn. Only the profile leaves this function.
    nonisolated private static func run(library: PersonalStyleLibrary,
                                        progress: @escaping @Sendable (Int) -> Void) -> Outcome {
        let read: MessagesDatabase.ReadResult
        do {
            read = try MessagesDatabase.readSentMessages(progress: progress)
        } catch {
            return .failed("Jott couldn\u{2019}t read your messages.")
        }
        let result = PersonalStyleLearner.learn(
            from: read.messages, lexicon: .system(), embedder: library.sentenceEmbedder, now: Date(),
            looksLikeName: PersonalStyleNames.looksLikeName, containsName: PersonalStyleNames.containsName)
        switch result {
        case .success(let profile):
            return .learned(profile)
        case .failure(.tooFewMessages(let count)):
            return .failed(count == 0
                ? "Jott found no sent messages to learn from."
                : "Jott found only \(count) sent messages. It needs at least \(PersonalStyleLearner.minimumMessages) to learn your style.")
        }
    }

    static func summary(_ profile: PersonalStyleProfile) -> JotPersonalStyleSummary {
        JotPersonalStyleSummary(
            description: PersonalStyleHints.summary(profile.fingerprint),
            topEmojis: PersonalStyleHints.usualEmojis(profile.fingerprint).prefix(8).map { $0 },
            messageCount: profile.analysedCount,
            learnedAt: profile.learnedAt,
            examples: profile.examples.map { JotPersonalStyleExample(id: $0.id, text: $0.text) })
    }
}
