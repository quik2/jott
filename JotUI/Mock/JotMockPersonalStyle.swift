import Foundation
import Observation

/// The texting-style section's stand-in for the preview. Its "messages" are
/// invented (an octopus, a cactus, an otter); nothing is read from Messages.
@MainActor @Observable
final class MockPersonalStyle: JotPersonalStyleServicing {
    private(set) var state: JotPersonalStyleState
    private(set) var hasSavedStyle: Bool
    @ObservationIgnored private var saved: JotPersonalStyleSummary?

    /// `--personal-style` values: none (no section), not-learned (default),
    /// needs-permission, waiting (with the drag panel), waiting-restart,
    /// learning, learned, learned-examples (with the examples sheet open),
    /// failed. "Allow access" pretends access arrives after a few seconds.
    static func make(state name: String) -> MockPersonalStyle? {
        switch name {
        case "none": return nil
        case "needs-permission": return MockPersonalStyle(.needsPermission)
        case "waiting":
            let mock = MockPersonalStyle(.waitingForAccess(restartSuggested: false))
            JotAccessHelperPanel.shared.show {}
            return mock
        case "waiting-restart": return MockPersonalStyle(.waitingForAccess(restartSuggested: true))
        case "learning": return MockPersonalStyle(.learning("Reading your sent messages\u{2026} 6,000 so far"))
        case "learned": return MockPersonalStyle(.learned(sample), saved: sample)
        case "learned-examples":
            JotPersonalStyleHooks.opensExamples = true
            return MockPersonalStyle(.learned(sample), saved: sample)
        case "failed": return MockPersonalStyle(.failed("Jott found only 12 sent messages. It needs at least 50 to learn your style."))
        default: return MockPersonalStyle(.notLearned)
        }
    }

    init(_ state: JotPersonalStyleState, saved: JotPersonalStyleSummary? = nil) {
        self.state = state
        self.saved = saved
        hasSavedStyle = saved != nil
    }

    /// Pretends to read for a moment, then shows the sample.
    func learn() {
        state = .learning("Reading your sent messages\u{2026}")
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.4))
            saved = Self.sample
            hasSavedStyle = true
            state = .learned(Self.sample)
        }
    }

    /// Shows the drag panel and waits; access "arrives" after 4 s.
    func allowAccess() {
        state = .waitingForAccess(restartSuggested: false)
        JotAccessHelperPanel.shared.show {}
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            guard case .waitingForAccess = state else { return }
            JotAccessHelperPanel.shared.close()
            learn()
        }
    }

    func restart() {}

    func setSectionVisible(_ visible: Bool) {}

    func showSaved() {
        JotAccessHelperPanel.shared.close()
        state = saved.map { .learned($0) } ?? .notLearned
    }

    func forget() {
        saved = nil
        hasSavedStyle = false
        state = .notLearned
    }

    func removeExample(_ id: JotPersonalStyleExample.ID) {
        guard var summary = saved else { return }
        summary.examples.removeAll { $0.id == id }
        saved = summary
        state = .learned(summary)
    }

    static let sample = JotPersonalStyleSummary(
        description: "Writes in lowercase, even \u{2018}i\u{2019}, almost never ends with a full stop, uses \u{2018}rn\u{2019}, \u{2018}tmrw\u{2019}, \u{2018}lmk\u{2019}; uses emoji rarely (\u{1F419}, \u{1F335}, \u{1F9A6}); usually 4\u{2013}11 words, often over several messages in a row.",
        topEmojis: ["\u{1F419}", "\u{1F335}", "\u{1F9A6}", "\u{1FA81}", "\u{1FAD6}"],
        messageCount: 8_642,
        learnedAt: Date(timeIntervalSince1970: 1_796_342_400),
        examples: [
            "the octopus got out of the tank again rn",
            "lmk if the cactus needs a bigger pot",
            "tmrw im bringing the kite up the hill",
            "did the otter documentary make u cry too",
            "teapot shop opens at 9 lol",
            "ok the kite is stuck in the tree again \u{1FA81}",
            "omw with the snacks for the octopus",
            "i think the cactus is thriving honestly \u{1F335}",
            "wait the otters hold hands when they sleep??",
            "cant believe the kite survived that",
        ].enumerated().map { JotPersonalStyleExample(id: "e\($0.offset)", text: $0.element) })
}
