import Foundation

/// The text of a Messages `attributedBody`: an `NSAttributedString` written
/// with the old `NSArchiver` ("typedstream") format. On current macOS the
/// `text` column is often empty and the message's text is only here.
///
/// This reads the one string it needs without unarchiving anything: no
/// classes are instantiated from the data, so a malformed or hostile blob
/// can at worst fail to decode. Any doubt returns nil, and the caller skips
/// the message.
///
/// The format, as far as it matters here: the stream starts with a version
/// byte and the signature "streamtyped"; objects follow, each introduced by
/// 0x84 and its class chain (each class name with its length and a version
/// byte), so the attributed string's class (NSAttributedString or
/// NSMutableAttributedString) is followed by NSObject and then the class of
/// its string (NSString or NSMutableString). That string's contents are the
/// type "+" (0x84 0x01 0x2B, a C string with a length), then the length as
/// a typedstream integer (one byte below 0x80; 0x81 and two bytes; 0x82 and
/// four bytes, little-endian), then that many bytes of UTF-8.
///
/// Pure; the test runner compiles this file.
enum AttributedBodyDecoder {
    static let signature = Array("streamtyped".utf8)
    /// The longest text accepted, in bytes. Messages over 500 characters are
    /// skipped anyway; this only bounds a corrupt length.
    static let maxBytes = 1 << 20

    static func text(from data: Data) -> String? {
        let bytes = [UInt8](data)
        guard bytes.count > signature.count + 2, Array(bytes[2..<(2 + signature.count)]) == signature else {
            return nil
        }
        // The first string class after the attributed string's class.
        guard let classEnd = firstStringClassEnd(in: bytes) else { return nil }
        // Its contents: "+" within a few bytes (the rest of the class
        // chain, NSMutableString's superclass NSString, and a reference byte
        // come first).
        let window = min(bytes.count, classEnd + 48)
        var position = classEnd
        var contentStart: Int?
        while position + 2 < window {
            if bytes[position] == 0x84, bytes[position + 1] == 0x01, bytes[position + 2] == 0x2B {
                contentStart = position + 3
                break
            }
            position += 1
        }
        guard let start = contentStart, let (length, lengthBytes) = integer(in: bytes, at: start) else { return nil }
        let textStart = start + lengthBytes
        guard length > 0, length <= maxBytes, textStart + length <= bytes.count else { return nil }
        return String(bytes: bytes[textStart..<(textStart + length)], encoding: .utf8)
    }

    /// The index just past "NSString" or "NSMutableString" written as a
    /// class name (its length byte before it, a version byte after it).
    private static func firstStringClassEnd(in bytes: [UInt8]) -> Int? {
        let names = ["NSString", "NSMutableString"].map { Array($0.utf8) }
        var index = 1
        while index < bytes.count {
            for name in names where index + name.count < bytes.count && bytes[index - 1] == UInt8(name.count) {
                if bytes[index] == name[0] && Array(bytes[index..<(index + name.count)]) == name {
                    // Skip the version byte.
                    return index + name.count + 1
                }
            }
            index += 1
        }
        return nil
    }

    /// A typedstream integer: (value, bytes it took).
    static func integer(in bytes: [UInt8], at index: Int) -> (Int, Int)? {
        guard index < bytes.count else { return nil }
        let first = bytes[index]
        switch first {
        case 0x00..<0x80:
            return (Int(first), 1)
        case 0x81:
            guard index + 2 < bytes.count else { return nil }
            return (Int(bytes[index + 1]) | Int(bytes[index + 2]) << 8, 3)
        case 0x82:
            guard index + 4 < bytes.count else { return nil }
            let value = Int(bytes[index + 1]) | Int(bytes[index + 2]) << 8
                | Int(bytes[index + 3]) << 16 | Int(bytes[index + 4]) << 24
            return (value, 5)
        default:
            // Negative values and the format's markers are never a length.
            return nil
        }
    }
}
