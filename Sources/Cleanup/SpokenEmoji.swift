import Foundation

/// "that's lit fire emoji" → "that's lit 🔥". A word or name said right before
/// "emoji" becomes that emoji, the way people dictate them. Names come from
/// Unicode itself (every emoji has one: FIRE, THUMBS UP SIGN, ...) plus a short
/// list of what people actually say ("laughing", "skull", "heart eyes").
/// A name Jott does not know is left exactly as said.
enum SpokenEmoji {
    static func apply(_ text: String) -> String {
        guard text.range(of: "emoji", options: .caseInsensitive) != nil else { return text }
        let ns = text as NSString
        var output = ""
        var last = 0
        for match in trigger.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let wordsRange = match.range(at: 1)
            let words = ns.substring(with: wordsRange)
                .split(whereSeparator: { $0 == " " }).map { String($0) }
            // The longest run of words just before "emoji" that names one.
            var found: (emoji: String, start: Int)?
            for take in stride(from: min(words.count, maxNameWords), through: 1, by: -1) {
                let name = words.suffix(take).joined(separator: " ")
                if let emoji = lookup(name) {
                    let dropped = words.dropLast(take).joined(separator: " ")
                    found = (emoji, wordsRange.location + (dropped.isEmpty ? 0 : (dropped as NSString).length + 1))
                    break
                }
            }
            guard var (emoji, start) = found else { continue }
            // "two fire emojis" → 🔥🔥
            let before = ns.substring(with: NSRange(location: last, length: start - last))
            if let count = countWord(endOf: before) {
                emoji = String(repeating: emoji, count: count.value)
                start -= count.length
            }
            output += ns.substring(with: NSRange(location: last, length: start - last)) + emoji
            last = match.range.location + match.range.length
        }
        guard last > 0 else { return text }
        output += ns.substring(from: last)
        return output
    }

    /// Nobody writes "lit 🔥." Speech recognition ends a sentence with a full
    /// stop even when it ended on an emoji, so a single full stop right after
    /// an emoji (before a space or the end) is dropped. "..." stays. Runs last,
    /// after Style and Polish, so neither can put it back.
    static func noFullStopAfterEmoji(_ text: String) -> String {
        guard text.contains(".") else { return text }
        let ns = text as NSString
        var output = ""
        var last = 0
        for match in fullStopAfterEmoji.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let dot = match.range(at: 1)
            output += ns.substring(with: NSRange(location: last, length: dot.location - last))
            last = dot.location + dot.length
        }
        guard last > 0 else { return text }
        return output + ns.substring(from: last)
    }

    private static let fullStopAfterEmoji = try! NSRegularExpression(
        pattern: "(?<=[\\p{Extended_Pictographic}\\x{FE0F}\\x{20E3}\\x{1F1E6}-\\x{1F1FF}])(\\.)(?!\\.)(?=\\s|$)")

    static func lookup(_ name: String) -> String? {
        let key = name.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .trimmingCharacters(in: CharacterSet(charactersIn: ",.!?"))
        return aliases[key] ?? unicodeNames[key]
    }

    private static let maxNameWords = 5

    /// Up to five words (none of them "emoji" itself, so "party emoji cake emoji" is two), then "emoji" or "emojis" as a whole word.
    private static let trigger = try! NSRegularExpression(
        pattern: "(?i)((?:(?!emojis?\\b)[\\p{L}\\p{N}'\u{2019}-]+ ){0,4}(?!emojis?\\b)[\\p{L}\\p{N}'\u{2019}-]+) emojis?\\b")

    private static let counts: [String: Int] = ["two": 2, "three": 3, "2": 2, "3": 3]

    private static func countWord(endOf text: String) -> (value: Int, length: Int)? {
        let trimmed = text.hasSuffix(" ") ? String(text.dropLast()) : text
        guard let word = trimmed.split(separator: " ").last,
              let value = counts[word.lowercased()] else { return nil }
        return (value, (String(word) as NSString).length + (text.hasSuffix(" ") ? 1 : 0))
    }

    /// What people say, where it differs from the Unicode name.
    private static let aliases: [String: String] = [
        "laughing": "😂", "crying laughing": "😂", "laughing crying": "😂", "lol": "😂",
        "rolling on the floor laughing": "🤣", "dying": "💀", "skull": "💀", "dead": "💀",
        "heart": "❤️", "red heart": "❤️", "heart eyes": "😍",
        "smiley": "😊", "smile": "😊", "smiling": "😊", "happy": "😊", "blush": "😊",
        "sad": "😢", "crying": "😭", "sobbing": "😭", "cry": "😭",
        "thumbs up": "👍", "thumbs down": "👎", "ok": "👌", "okay": "👌",
        "pray": "🙏", "praying": "🙏", "prayer": "🙏",
        "clap": "👏", "clapping": "👏", "eyes": "👀", "eye roll": "🙄", "rolling eyes": "🙄",
        "hundred": "💯", "one hundred": "💯", "100": "💯", "a hundred": "💯",
        "party": "🎉", "celebrate": "🎉", "tada": "🎉", "confetti": "🎉",
        "wink": "😉", "winking": "😉", "kiss": "😘", "thinking": "🤔", "shrug": "🤷",
        "facepalm": "🤦", "face palm": "🤦", "sweat": "😅", "nervous": "😅", "grimace": "😬",
        "cool": "😎", "sunglasses": "😎", "angry": "😠", "mad": "😠", "shocked": "😮",
        "mind blown": "🤯", "exploding head": "🤯", "salute": "🫡", "melting": "🫠",
        "muscle": "💪", "flex": "💪", "strong": "💪", "wave": "👋", "waving": "👋",
        "check": "✅", "check mark": "✅", "checkmark": "✅", "x": "❌", "cross": "❌",
        "star": "⭐", "sparkles": "✨", "sparkle": "✨", "rocket": "🚀", "goat": "🐐",
        "cap": "🧢", "no cap": "🧢", "money": "💰", "cake": "🎂", "birthday": "🎂",
        "pizza": "🍕", "coffee": "☕", "beer": "🍺", "fire": "🔥", "lit": "🔥",
        "sun": "☀️", "moon": "🌙", "rainbow": "🌈", "poop": "💩", "ghost": "👻",
        "peace": "✌️", "peace sign": "✌️", "fingers crossed": "🤞", "point up": "☝️",
        "upside down": "🙃", "upside down face": "🙃", "smirk": "😏", "sleepy": "😴",
        "sick": "🤢", "puke": "🤮", "vomit": "🤮", "nerd": "🤓", "clown": "🤡",
        "devil": "😈", "angel": "😇", "hug": "🤗", "hugging": "🤗", "zipper mouth": "🤐",
    ]

    /// Every emoji's name. First macOS's own list (the names the emoji
    /// picker uses, flags and families included: "woman technologist",
    /// "flag of Japan", also said as "Japan flag"), then Unicode's names for
    /// anything it lacks. Each also without a trailing "face" or "sign".
    private static let unicodeNames: [String: String] = {
        var map: [String: String] = [:]
        func add(_ name: String, _ emoji: String) {
            let name = name.lowercased()
            var keys = [name]
            for suffix in [" face", " sign"] where name.hasSuffix(suffix) {
                keys.append(String(name.dropLast(suffix.count)))
            }
            if name.hasPrefix("flag of ") {
                let place = name.dropFirst("flag of ".count)
                keys += ["\(place) flag", "\(place)n flag"]
                if place.hasPrefix("the ") { keys.append("\(place.dropFirst(4)) flag") }
            }
            for key in keys where map[key] == nil { map[key] = emoji }
        }
        let appleNames = "/System/Library/PrivateFrameworks/CoreEmoji.framework/Versions/A/Resources/en.lproj/AppleName.strings"
        if let data = FileManager.default.contents(atPath: appleNames),
           let names = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String] {
            for (emoji, name) in names { add(name, emoji) }
        }
        for range: ClosedRange<UInt32> in [0x2600...0x27BF, 0x1F300...0x1FAFF] {
            for value in range {
                guard let scalar = Unicode.Scalar(value),
                      scalar.properties.isEmoji,
                      let name = scalar.properties.name else { continue }
                add(name, scalar.properties.isEmojiPresentation ? String(scalar) : String(scalar) + "\u{FE0F}")
            }
        }
        return map
    }()
}
