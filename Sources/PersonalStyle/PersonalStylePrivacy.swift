import Foundation

/// What must never be kept from a message. A message that mentions money or
/// carries a code (any run of four or more digits: one-time codes, card and
/// account numbers, postcodes, years) is never kept at all. Links, email
/// addresses, @handles, phone numbers, street addresses and anything that
/// looks like code or a password are stripped. The example bank keeps only
/// messages that needed no stripping, so every kept example is the user's
/// own words, whole. Pure; the test runner compiles this file.
enum PersonalStylePrivacy {
    /// The text with every link, address, number or piece of code removed,
    /// or nil when the message must not be kept in any form.
    static func strip(_ text: String) -> String? {
        if mentionsMoney(text) || hasCode(text) || hasSecretLikeToken(text) { return nil }
        var result = text
        for pattern in strippedPatterns {
            result = pattern.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result),
                                                      withTemplate: " ")
        }
        result = result.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when nothing in the message had to be stripped.
    static func isSafeToKeep(_ text: String) -> Bool {
        guard let stripped = strip(text) else { return false }
        return stripped == text.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A web address, with or without its scheme.
    static func isLink(_ token: String) -> Bool {
        let range = NSRange(token.startIndex..., in: token)
        return [link, bareDomain].contains { pattern in
            pattern.firstMatch(in: token, range: range).map { $0.range == range } ?? false
        }
    }

    /// A currency sign or a number with a currency word, or a payment app
    /// mentioned with a number.
    static func mentionsMoney(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        if money.firstMatch(in: text, range: range) != nil { return true }
        return paymentApp.firstMatch(in: text, range: range) != nil && text.contains(where: \.isNumber)
    }

    /// Four or more digits in a row (separators allowed inside, as in
    /// "123 456" or "12-34-56"): codes, card and phone numbers, postcodes.
    static func hasCode(_ text: String) -> Bool {
        digitRun.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// A token mixing letters with digits or symbols the way passwords and
    /// keys do ("Xk9#pq2", "a1b2c3d4").
    static func hasSecretLikeToken(_ text: String) -> Bool {
        text.split(whereSeparator: \.isWhitespace).contains { token in
            let t = String(token)
            guard t.count >= 6, !isLink(t), !t.contains("@"), !isTime(t) else { return false }
            let letters = t.filter(\.isLetter).count, digits = t.filter(\.isNumber).count
            let symbols = t.filter { !$0.isLetter && !$0.isNumber && !".,!?'’\"()-".contains($0) && !$0.isEmojiLike }.count
            return letters > 0 && digits > 0 && (digits >= 2 || symbols > 0)
        }
    }

    /// "10:30pm", "7am": a time, not a secret.
    static func isTime(_ token: String) -> Bool {
        token.range(of: #"^\d{1,2}(:\d{2})?\s?(am|pm)?[.,!?]*$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: - Patterns

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    static let link = regex(#"(https?://|www\.)\S+"#)
    static let bareDomain = regex(#"\b[a-z0-9][a-z0-9-]*(\.[a-z0-9-]+)*\.(com|net|org|io|co|app|dev|me|ly|gl|gg|tv|edu|gov|uk|us|ca|au|de|fr|es|it|nl|info|biz|xyz|ai|link|page|so|to)\b(/\S*)?"#)
    static let email = regex(#"[^\s@]+@[^\s@]+\.[a-z]{2,}"#)
    static let handle = regex(#"(^|\s)@\w+"#)
    /// Seven or more digits with spaces, dots, dashes or brackets between.
    static let phone = regex(#"\+?\(?\d[\d\s().-]{5,}\d"#)
    static let streetAddress = regex(#"\b\d{1,5}\s+(\w+\s+){0,3}(st|street|ave|avenue|rd|road|blvd|boulevard|dr|drive|ln|lane|way|ct|court|pl|place|pkwy|parkway|hwy|highway|ter|terrace|cir|circle|sq|square)\b\.?"#)
    static let unit = regex(#"\b(apt|apartment|suite|ste|unit|flat)\s*#?\s*\w+"#)
    /// Code and commands: backticks, braces, arrows, comparisons, calls,
    /// paths, file names, shell prompts.
    static let code = regex(#"`|[{}]|</?[a-z][a-z0-9]*[\s/>]|=>|->|==|!=|&&|\|\||\w+\(\)|\w+\.\w+\(|(^|\s)(/[\w.-]+){2,}|\b[\w-]+\.(swift|py|js|ts|tsx|json|md|sh|rb|go|rs|java|kt|cpp|c|h|yml|yaml|toml|txt|pdf|png|jpg|zip)\b|(^|\s)(\$|sudo|cd|git|npm|brew)\s"#)
    static let money = regex(#"[$€£¥₹₩₽¢]\s?\d|\d\s?[$€£¥₹]|\b\d+([.,]\d+)?\s?(k|m)?\s?(dollars?|bucks|usd|eur|euros?|gbp|pounds?|quid|cents?|grand)\b|\b\d+(\.\d+)?k\b"#)
    static let paymentApp = regex(#"\b(venmo|zelle|paypal|cash ?app|revolut|splitwise|iban|invoice|owe)\b"#)
    static let digitRun = regex(#"\d([\s.-]?\d){3,}"#)

    static let strippedPatterns = [link, email, handle, phone, streetAddress, unit, code, bareDomain]
}

extension Character {
    /// An emoji or pictograph (not a digit, "#" or "*", which are emoji too
    /// in Unicode's tables because of keycaps).
    var isEmojiLike: Bool {
        unicodeScalars.contains { scalar in
            scalar.properties.isEmojiPresentation
                || (scalar.properties.isEmoji && scalar.value >= 0x2190 && scalar.value != 0x20E3)
        }
    }
}
