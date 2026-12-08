import Foundation

/// The pure decisions `JotUpdater fetch-model` makes before and while it
/// downloads: what to do with a partial file, whether there is room, and
/// whether a server's answer to a range request is the range asked for.
enum PolishModelFetchPlan {
    /// Free space kept after the download, so filling the disk with a model
    /// never leaves the Mac without room to work: 2 GB.
    static let spaceReserve: Int64 = 2_000_000_000

    /// What to do with `<file>.part`, given its size.
    enum Resume: Equatable {
        /// No partial file (or an empty one): download from the start.
        case fresh
        /// Ask for the rest with `Range: bytes=<from>-`.
        case resume(from: Int64)
        /// The partial file is complete: only verify it.
        case verifyOnly
        /// Larger than the file can be: delete it and start again.
        case restart
    }

    static func resume(partSize: Int64?, expected: Int64) -> Resume {
        guard let partSize, partSize > 0 else { return .fresh }
        if partSize < expected { return .resume(from: partSize) }
        if partSize == expected { return .verifyOnly }
        return .restart
    }

    enum Space: Equatable {
        case enough
        /// Not enough; the free space the fetch needs (not the shortfall).
        case needed(Int64)
    }

    /// Enough when the free space covers the bytes still to download plus
    /// `spaceReserve`. Hashing and renaming need no extra space.
    static func space(available: Int64, remaining: Int64, reserve: Int64 = spaceReserve) -> Space {
        let needed = max(0, remaining) + reserve
        return available >= needed ? .enough : .needed(needed)
    }

    /// Bytes still to download for one file, from what is on disk: nothing
    /// when the file is in place, the rest when a usable partial file exists.
    static func remaining(expected: Int64, inPlace: Bool, partSize: Int64?) -> Int64 {
        if inPlace { return 0 }
        switch resume(partSize: partSize, expected: expected) {
        case .fresh, .restart: return expected
        case let .resume(from): return expected - from
        case .verifyOnly: return 0
        }
    }

    /// True when a `Content-Range` header answers `Range: bytes=<start>-` for
    /// a file of `total` bytes: exactly `bytes <start>-<total - 1>/<total>`.
    static func contentRange(_ header: String?, matchesStart start: Int64, total: Int64) -> Bool {
        guard let header, let range = parseContentRange(header) else { return false }
        return range.start == start && range.end == total - 1 && range.total == total
    }

    /// `bytes <start>-<end>/<total>` with decimal numbers and start <= end < total.
    static func parseContentRange(_ header: String) -> (start: Int64, end: Int64, total: Int64)? {
        let text = header.trimmingCharacters(in: .whitespaces)
        guard text.hasPrefix("bytes ") else { return nil }
        let spec = text.dropFirst("bytes ".count)
        let halves = spec.split(separator: "/", omittingEmptySubsequences: false)
        guard halves.count == 2 else { return nil }
        let bounds = halves[0].split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2, let start = number(bounds[0]), let end = number(bounds[1]),
              let total = number(halves[1]), start <= end, end < total else { return nil }
        return (start, end, total)
    }

    private static func number(_ text: Substring) -> Int64? {
        guard (1...19).contains(text.utf8.count),
              text.utf8.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }) else { return nil }
        return Int64(text)
    }
}
