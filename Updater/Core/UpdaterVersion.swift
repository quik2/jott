import Foundation

/// A release version such as `1.2` or `1.2.3`: one to four parts, each a
/// number of at most six digits without leading zeros. Versions compare
/// numerically part by part, and a missing part counts as zero, so `1.2`
/// equals `1.2.0` and `1.10` is newer than `1.9`.
struct UpdaterVersion: Comparable, CustomStringConvertible {
    /// Longest version text accepted, in bytes.
    static let maxLength = 32

    let parts: [Int]
    let text: String

    init?(_ text: String) {
        guard (1...Self.maxLength).contains(text.utf8.count) else { return nil }
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(pieces.count) else { return nil }
        var parts: [Int] = []
        for piece in pieces {
            let bytes = Array(piece.utf8)
            guard (1...6).contains(bytes.count),
                  bytes.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }),
                  !(bytes.count > 1 && bytes[0] == UInt8(ascii: "0")),
                  let value = Int(piece) else { return nil }
            parts.append(value)
        }
        self.parts = parts
        self.text = text
    }

    /// A release tag: `v` followed by a version, such as `v1.2.3`.
    init?(tag: String) {
        guard tag.hasPrefix("v") else { return nil }
        self.init(String(tag.dropFirst()))
    }

    var tag: String { "v" + text }
    var description: String { text }

    static func compare(_ a: UpdaterVersion, _ b: UpdaterVersion) -> Int {
        for index in 0..<max(a.parts.count, b.parts.count) {
            let left = index < a.parts.count ? a.parts[index] : 0
            let right = index < b.parts.count ? b.parts[index] : 0
            if left != right { return left < right ? -1 : 1 }
        }
        return 0
    }

    static func == (a: UpdaterVersion, b: UpdaterVersion) -> Bool { compare(a, b) == 0 }
    static func < (a: UpdaterVersion, b: UpdaterVersion) -> Bool { compare(a, b) < 0 }
}
