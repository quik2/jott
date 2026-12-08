import Foundation

enum DictationFlowTests {
    static func run() {
        ownership()
        pasteDelivery()
    }

    /// The regression: dictation A is cancelled while transcribing, B starts
    /// and stops, then A's late result or cancellation arrives.
    private static func ownership() {
        var ownership = DictationOwnership()
        TestSupport.expect(ownership.current == nil, "Nobody owns the state at first")

        let first = ownership.begin()
        TestSupport.expect(ownership.owns(first), "A new dictation owns the state")
        ownership.abandon()
        TestSupport.expect(!ownership.owns(first), "Cancelling gives up ownership")

        let second = ownership.begin()
        TestSupport.expect(second != first, "Every dictation gets a new ID")
        TestSupport.expect(!ownership.finish(first), "A cancelled dictation cannot finish the next one")
        TestSupport.expect(ownership.owns(second), "The next dictation still owns the state")
        TestSupport.expect(ownership.finish(second), "The owner finishes")
        TestSupport.expect(!ownership.finish(second), "Finishing twice does nothing")
        TestSupport.expect(ownership.current == nil, "Finished: back to rest")

        // A second dictation recorded while the first transcribes: both in
        // flight, each finishes for itself, the state is at rest after both.
        let third = ownership.begin()
        let fourth = ownership.begin()
        TestSupport.expect(ownership.owns(third) && ownership.owns(fourth), "Both dictations are in flight")
        TestSupport.expectEqual(ownership.current, fourth)
        TestSupport.expect(ownership.finish(third), "The first finishes")
        TestSupport.expect(!ownership.isEmpty && ownership.owns(fourth), "The second is still in flight")
        TestSupport.expect(ownership.finish(fourth), "The second finishes")
        TestSupport.expect(ownership.isEmpty, "Both done: back to rest")
        let fifth = ownership.begin()
        let sixth = ownership.begin()
        ownership.abandon()
        TestSupport.expect(!ownership.owns(fifth) && !ownership.owns(sixth), "Esc abandons every dictation in flight")
    }

    private static func pasteDelivery() {
        TestSupport.expectEqual(PasteDelivery.decide(accessibilityTrusted: true, secureInputEnabled: false), .paste)
        TestSupport.expectEqual(
            PasteDelivery.decide(accessibilityTrusted: false, secureInputEnabled: false),
            .clipboardOnly(.noAccessibility)
        )
        TestSupport.expectEqual(
            PasteDelivery.decide(accessibilityTrusted: true, secureInputEnabled: true),
            .clipboardOnly(.secureInput)
        )
        TestSupport.expectEqual(
            PasteDelivery.decide(accessibilityTrusted: false, secureInputEnabled: true),
            .clipboardOnly(.noAccessibility)
        )
        TestSupport.expectEqual(PasteDelivery.clipboardOnlyNotice, "Copied. Press ⌘V to paste.")
        // Typed only into the app the dictation was for.
        TestSupport.expectEqual(PasteDelivery.decide(accessibilityTrusted: true, secureInputEnabled: false,
                                                     targetProcess: 42, frontmostProcess: 42), .paste)
        TestSupport.expectEqual(PasteDelivery.decide(accessibilityTrusted: true, secureInputEnabled: false,
                                                     targetProcess: 42, frontmostProcess: 7), .clipboardOnly(.targetChanged))
        TestSupport.expectEqual(PasteDelivery.decide(accessibilityTrusted: true, secureInputEnabled: false,
                                                     targetProcess: 42, frontmostProcess: nil), .clipboardOnly(.targetChanged))
        TestSupport.expectEqual(PasteDelivery.decide(accessibilityTrusted: true, secureInputEnabled: false,
                                                     targetProcess: nil, frontmostProcess: 7), .paste)
        TestSupport.expectEqual(PasteDelivery.decide(accessibilityTrusted: false, secureInputEnabled: false,
                                                     targetProcess: 42, frontmostProcess: 7), .clipboardOnly(.noAccessibility))
    }
}
