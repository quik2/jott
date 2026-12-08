import Foundation

/// Which sent messages say something about how the user texts. A message is
/// skipped when it is a reaction, an attachment with no words, empty, only
/// a link, an app or system message, a voice message, unsent, or longer than
/// `maxCharacters`. Pure; the test runner compiles this file.
enum SentMessageFilter {
    enum Skip: String, CaseIterable, Sendable, Error {
        case reaction, attachmentOnly = "attachment only", empty, linkOnly = "link only"
        case tooLong = "too long", appMessage = "app message", undecodable
    }

    static let maxCharacters = 500

    /// What Messages' row says besides the text. Defaults are an ordinary message.
    struct Row: Sendable {
        var text: String?
        /// `associated_message_type`: 0 for a message; 2000–3007 are tapbacks
        /// and their removals, other values stickers and replies' metadata.
        var associatedType: Int = 0
        /// `cache_has_attachments`.
        var hasAttachments = false
        /// `item_type`: 0 for a message; other values are group events
        /// (renames, members joining) with no text of the user's.
        var itemType: Int = 0
        /// `balloon_bundle_id`: set for messages from an iMessage app
        /// (Apple Pay, games, polls). Link previews say so too, but those
        /// are caught as links.
        var balloonBundleID: String?
        var isAudio = false
        /// Unsent ("retracted") by the user.
        var isRetracted = false
    }

    /// The text to learn from, or why the row is skipped.
    static func evaluate(_ row: Row) -> Result<String, Skip> {
        if row.associatedType != 0 { return .failure(.reaction) }
        if row.itemType != 0 || row.isAudio || row.isRetracted { return .failure(.appMessage) }
        if let balloon = row.balloonBundleID, !balloon.isEmpty, !balloon.hasSuffix("URLBalloonProvider") {
            return .failure(.appMessage)
        }
        guard let raw = row.text else { return .failure(.undecodable) }
        let text = cleaned(raw)
        if text.isEmpty { return .failure(row.hasAttachments || raw.contains("\u{FFFC}") ? .attachmentOnly : .empty) }
        if isReactionText(text) { return .failure(.reaction) }
        if isOnlyLinks(text) { return .failure(.linkOnly) }
        if text.count > maxCharacters { return .failure(.tooLong) }
        return .success(text)
    }

    /// Without attachment placeholders (U+FFFC) and outer white space.
    static func cleaned(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Older Messages and SMS write a tapback as text: Loved “…”.
    static func isReactionText(_ text: String) -> Bool {
        let verbs = ["Loved", "Liked", "Disliked", "Laughed at", "Emphasized", "Questioned"]
        let objects = ["an image", "a movie", "an attachment", "a sticker", "an audio message"]
        return verbs.contains { verb in
            (text.hasPrefix(verb + " \u{201C}") && text.hasSuffix("\u{201D}"))
                || (text.hasPrefix(verb + " \"") && text.hasSuffix("\""))
                || objects.contains { text == verb + " " + $0 }
        }
    }

    /// One or more links and nothing else.
    static func isOnlyLinks(_ text: String) -> Bool {
        let tokens = text.split(whereSeparator: { $0.isWhitespace })
        return !tokens.isEmpty && tokens.allSatisfy { PersonalStylePrivacy.isLink(String($0)) }
    }
}
