import Foundation

enum SpokenEmojiTests {
    static func run() {
        let cases: [(String, String)] = [
            ("that's lit fire emoji", "that's lit 🔥"),
            ("That's lit fire emoji.", "That's lit 🔥."),
            ("Fire emoji", "🔥"),
            ("sounds good thumbs up emoji", "sounds good 👍"),
            ("omg crying laughing emoji", "omg 😂"),
            ("love you heart emoji", "love you ❤️"),
            ("we did it two fire emojis", "we did it 🔥🔥"),
            ("happy birthday party emoji cake emoji", "happy birthday 🎉 🎂"),
            ("ok see you soon, eyes emoji, wink emoji", "ok see you soon, 👀, 😉"),
            ("I'm dead skull emoji", "I'm dead 💀"),
            // Unknown names and plain talk about emoji stay as said.
            ("what's your favorite emoji", "what's your favorite emoji"),
            ("I don't use emojis much", "I don't use emojis much"),
            ("the flurble emoji", "the flurble emoji"),
            ("no emoji here", "no emoji here"),
            ("", ""),
        ]
        for (said, expected) in cases {
            TestSupport.expectEqual(SpokenEmoji.apply(said), expected)
        }
        // No full stop after an emoji; "..." and ordinary sentences stay.
        TestSupport.expectEqual(SpokenEmoji.noFullStopAfterEmoji("🔥."), "🔥")
        TestSupport.expectEqual(SpokenEmoji.noFullStopAfterEmoji("That's lit 🔥. See you there."), "That's lit 🔥 See you there.")
        TestSupport.expectEqual(SpokenEmoji.noFullStopAfterEmoji("ok 👍..."), "ok 👍...")
        TestSupport.expectEqual(SpokenEmoji.noFullStopAfterEmoji("Landed 🇯🇵."), "Landed 🇯🇵")
        TestSupport.expectEqual(SpokenEmoji.noFullStopAfterEmoji("love it ❤️."), "love it ❤️")
        TestSupport.expectEqual(SpokenEmoji.noFullStopAfterEmoji("Version 2.0 is out."), "Version 2.0 is out.")
        // Straight from Unicode's names, no alias needed.
        TestSupport.expectEqual(SpokenEmoji.lookup("avocado"), "🥑")
        TestSupport.expectEqual(SpokenEmoji.lookup("Thumbs up"), "👍")
        TestSupport.expectEqual(SpokenEmoji.apply("landed in tokyo japan flag emoji"), "landed in tokyo 🇯🇵")
        TestSupport.expectEqual(SpokenEmoji.apply("on it woman technologist emoji"), "on it 👩\u{200D}💻")
    }
}
