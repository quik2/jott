import Foundation

/// Speech made with `say -o` (it writes a file and plays nothing), plus
/// silence and room noise written directly. Synthetic voices, not a real
/// user's: good for checking the pipeline end to end, not for judging
/// accuracy on a real voice.
struct Fixture {
    let name: String
    let url: URL
    /// What was said, as written for the voice.
    let spoken: String
    /// The words the pasted text should contain (after cleanup), compared
    /// case- and punctuation-blind.
    let expected: String
    /// Words that may or may not survive (fillers, "like"), ignored on both sides.
    var optional: Set<String> = []
}

enum Voice: String, CaseIterable {
    case samantha = "Samantha", daniel = "Daniel", karen = "Karen"
}

final class Fixtures: @unchecked Sendable {
    let folder: URL
    private(set) var all: [String: Fixture] = [:]

    init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    subscript(_ name: String) -> Fixture { all[name]! }

    @discardableResult
    func speech(_ name: String, _ voice: Voice, _ text: String, expected: String? = nil,
                optional: Set<String> = [], rate: Int? = nil) throws -> Fixture {
        let url = folder.appendingPathComponent("\(name).wav")
        if !FileManager.default.fileExists(atPath: url.path) {
            var args = ["-v", voice.rawValue, "-o", url.path, "--file-format=WAVE", "--data-format=LEI16@16000"]
            if let rate { args += ["-r", String(rate)] }
            args.append(text)
            guard Session.run("/usr/bin/say", args) == 0 else {
                throw AppLink.CommandError(description: "say failed for \(name)")
            }
        }
        let fixture = Fixture(name: name, url: url, spoken: text, expected: expected ?? text, optional: optional)
        all[name] = fixture
        return fixture
    }

    /// `seconds` of digital silence (`noise` 0) or soft random noise at about
    /// -50 dBFS, like a quiet room.
    @discardableResult
    func quiet(_ name: String, seconds: Double, noise: Double) throws -> Fixture {
        let url = folder.appendingPathComponent("\(name).wav")
        let rate = 16_000
        let count = Int(seconds * Double(rate))
        var generator = SystemRandomNumberGenerator()
        var samples = [Int16](repeating: 0, count: count)
        if noise > 0 {
            var smooth = 0.0
            for i in 0..<count {
                let white = Double.random(in: -1...1, using: &generator)
                smooth = 0.9 * smooth + 0.1 * white
                samples[i] = Int16(max(-32767, min(32767, smooth * noise * 32767 * 3)))
            }
        }
        try Self.writeWAV(samples, rate: rate, to: url)
        let fixture = Fixture(name: name, url: url, spoken: "", expected: "")
        all[name] = fixture
        return fixture
    }

    /// `base`'s speech followed by `seconds` of digital silence: a hands-free
    /// dictation left open after the words.
    @discardableResult
    func padded(_ name: String, _ base: String, silence seconds: Double) throws -> Fixture {
        let source = self[base]
        let samples = try Self.readPCM16(source.url) + [Int16](repeating: 0, count: Int(seconds * 16_000))
        let url = folder.appendingPathComponent("\(name).wav")
        try Self.writeWAV(samples, rate: 16_000, to: url)
        var fixture = source
        fixture = Fixture(name: name, url: url, spoken: source.spoken, expected: source.expected, optional: source.optional)
        all[name] = fixture
        return fixture
    }

    /// Bytes that are not audio at all, under a .wav name: transcription fails.
    @discardableResult
    func corrupt(_ name: String) throws -> Fixture {
        let url = folder.appendingPathComponent("\(name).wav")
        var bytes = [UInt8](repeating: 0, count: 50_000)
        for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
        try Data(bytes).write(to: url)
        let fixture = Fixture(name: name, url: url, spoken: "", expected: "")
        all[name] = fixture
        return fixture
    }

    /// Several fixtures one after another, with a short pause between them.
    @discardableResult
    func joined(_ name: String, _ parts: [String]) throws -> Fixture {
        var samples: [Int16] = []
        for part in parts {
            samples += try Self.readPCM16(self[part].url) + [Int16](repeating: 0, count: 8_000)
        }
        let url = folder.appendingPathComponent("\(name).wav")
        try Self.writeWAV(samples, rate: 16_000, to: url)
        let text = parts.map { self[$0].expected }.joined(separator: " ")
        let fixture = Fixture(name: name, url: url, spoken: text, expected: text)
        all[name] = fixture
        return fixture
    }

    /// The samples of a 16-bit mono WAV (finds the "data" chunk).
    static func readPCM16(_ url: URL) throws -> [Int16] {
        let data = try Data(contentsOf: url)
        var offset = 12
        while offset + 8 <= data.count {
            let id = String(decoding: data[offset..<offset + 4], as: UTF8.self)
            let size = Int(data[offset + 4]) | Int(data[offset + 5]) << 8 | Int(data[offset + 6]) << 16 | Int(data[offset + 7]) << 24
            if id == "data" {
                let body = data[(offset + 8)..<min(data.count, offset + 8 + size)]
                return stride(from: body.startIndex, to: body.endIndex - 1, by: 2).map {
                    Int16(bitPattern: UInt16(body[$0]) | UInt16(body[$0 + 1]) << 8)
                }
            }
            offset += 8 + size + (size % 2)
        }
        throw AppLink.CommandError(description: "no data chunk in \(url.lastPathComponent)")
    }

    static func writeWAV(_ samples: [Int16], rate: Int, to url: URL) throws {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        let bytes = samples.count * 2
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + bytes))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(rate)); append(UInt32(rate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(UInt32(bytes))
        for s in samples { append(s) }
        try data.write(to: url)
    }

    /// Length of a WAV made here (16 kHz, 16-bit mono), from its size.
    static func seconds(of url: URL) -> Double {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.doubleValue ?? 0
        return max(0, size - 44) / 32_000
    }
}

/// Word-level comparison used by every check.
enum Words {
    /// Lower case, curly quotes made straight, punctuation dropped (apostrophes
    /// inside words kept), split on whitespace.
    static func normalize(_ text: String) -> [String] {
        let straight = text.replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .lowercased()
        var cleaned = ""
        let scalars = Array(straight.unicodeScalars)
        for (i, ch) in scalars.enumerated() {
            if CharacterSet.alphanumerics.contains(ch) {
                cleaned.unicodeScalars.append(ch)
            } else if ch == "'", i > 0, i + 1 < scalars.count,
                      CharacterSet.letters.contains(scalars[i - 1]), CharacterSet.letters.contains(scalars[i + 1]) {
                cleaned.unicodeScalars.append(ch)
            } else if ch == "-" || CharacterSet.whitespacesAndNewlines.contains(ch) || CharacterSet.punctuationCharacters.contains(ch) {
                cleaned.append(" ")
            }
        }
        return cleaned.split(separator: " ").map(String.init)
    }

    static func same(_ actual: String, _ expected: String, optional: Set<String> = []) -> Bool {
        normalize(actual).filter { !optional.contains($0) } == normalize(expected).filter { !optional.contains($0) }
    }

    /// Word error rate (substitutions + deletions + insertions) / reference words.
    static func errors(reference: [String], hypothesis: [String]) -> Int {
        var previous = Array(0...hypothesis.count)
        for (i, r) in reference.enumerated() {
            var current = [i + 1] + Array(repeating: 0, count: hypothesis.count)
            for (j, h) in hypothesis.enumerated() {
                current[j + 1] = min(previous[j + 1] + 1, current[j] + 1, previous[j] + (r == h ? 0 : 1))
            }
            previous = current
        }
        return previous[hypothesis.count]
    }
}
