import Foundation

/// Text helpers shared by Polish's projection, its meaning guard and the
/// evaluation tool. Pure and deterministic; the test runner compiles this file.
///
/// These are ports of the Python study that chose Polish's design: word
/// tokens, the stop and negation lists, difflib's matcher. The study is not
/// in this repository; "Polish" in docs/DESIGN.md has its numbers. Keep them
/// faithful: the projection and the guard were measured with exactly these
/// definitions, and a "small improvement" here changes what they accept.
enum PolishText {
    /// Hesitation sounds (never content).
    static let fillers: Set<String> = ["um", "uh", "uhm", "umm", "erm", "er", "ah", "eh", "hmm", "mm", "mhm"]

    /// Words that negate. A rewrite may never add or drop one of these.
    static let negations: Set<String> = [
        "not", "no", "never", "nothing", "none", "nobody", "neither", "nor", "without", "cannot", "can't",
        "don't", "doesn't", "didn't", "won't", "wouldn't", "isn't", "aren't", "wasn't", "weren't", "shouldn't",
        "couldn't", "haven't", "hasn't", "hadn't", "mustn't", "needn't", "ain't", "nowhere",
    ]

    /// Function words, which carry no content of their own.
    static let stopWords: Set<String> = Set("""
        a an the and or but so to of in on at for with by from as is are was were be been being it its this \
        that these those i you he she we they me him her us them my your his our their mine yours do does did \
        have has had will would can could should shall may might must just really very like okay ok yeah yes \
        well also then there here what which who whom whose when where why how if than too not no
        """.split(separator: " ").map(String.init)).union(fillers)

    /// Spoken numbers and ordinals that a rewrite may turn into digits.
    static let numberWords: Set<String> = Set("""
        zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen \
        seventeen eighteen nineteen twenty thirty forty fifty sixty seventy eighty ninety hundred thousand \
        million billion first second third half
        """.split(separator: " ").map(String.init))

    /// NFKC with typographic quotes made plain.
    static func normalized(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{201C}", with: "\"")
            .replacingOccurrences(of: "\u{201D}", with: "\"")
    }

    /// Lower-case word tokens, punctuation dropped: runs of ASCII letters and
    /// digits, with apostrophe suffixes kept ("don't", "Maria's").
    static func words(_ text: String) -> [String] {
        wordMatches(in: normalized(text)).map { $0.word.lowercased() }
    }

    /// The same tokens with their original capitals.
    static func casedWords(_ text: String) -> [String] {
        wordMatches(in: normalized(text)).map(\.word)
    }

    /// Words that are not function words or plain digits.
    static func content(_ words: [String]) -> [String] {
        words.filter { !stopWords.contains($0) && !isDigits($0) }
    }

    static func negationCount(_ words: [String]) -> Int {
        words.filter { negations.contains($0) || $0.hasSuffix("n't") }.count
    }

    static func isDigits(_ word: String) -> Bool {
        !word.isEmpty && word.unicodeScalars.allSatisfy { $0.properties.numericType == .decimal }
    }

    /// Runs of ASCII digits, as written (for the guard's number check).
    static func digitRuns(_ text: String) -> [String] {
        var runs: [String] = []
        var current = ""
        for scalar in text.unicodeScalars {
            if scalar.isASCIIDigit {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                runs.append(current)
                current = ""
            }
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    struct WordMatch {
        let word: String
        /// Everything after the word up to the next word (spaces, punctuation).
        let tail: String
    }

    /// `[A-Za-z0-9]+(?:'[A-Za-z]+)*` and what follows each match up to the next.
    static func wordMatches(in text: String) -> [WordMatch] {
        let scalars = Array(text.unicodeScalars)
        var matches: [(start: Int, end: Int)] = []
        var i = 0
        while i < scalars.count {
            guard scalars[i].isASCIIAlphanumeric else { i += 1; continue }
            let start = i
            while i < scalars.count, scalars[i].isASCIIAlphanumeric { i += 1 }
            // (?:'[A-Za-z]+)*
            while i + 1 < scalars.count, scalars[i] == "'", scalars[i + 1].isASCIILetter {
                i += 1
                while i < scalars.count, scalars[i].isASCIILetter { i += 1 }
            }
            matches.append((start, i))
        }
        return matches.enumerated().map { index, match in
            let tailEnd = index + 1 < matches.count ? matches[index + 1].start : scalars.count
            return WordMatch(
                word: String(String.UnicodeScalarView(scalars[match.start..<match.end])),
                tail: String(String.UnicodeScalarView(scalars[match.end..<tailEnd]))
            )
        }
    }

    /// Joined neighbours ("back end" also offers "backend"), as the guard's
    /// fuzzy pool: every word, and every run of two and three words glued.
    static func joinedPool(_ words: [String], upTo maximum: Int = 3) -> Set<String> {
        var pool = Set(words)
        if maximum >= 2 { for k in 0..<max(0, words.count - 1) { pool.insert(words[k] + words[k + 1]) } }
        if maximum >= 3 { for k in 0..<max(0, words.count - 2) { pool.insert(words[k] + words[k + 1] + words[k + 2]) } }
        return pool
    }

    /// Python's `str.split()`: runs of whitespace separate, none are kept.
    static func whitespaceTokens(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).map(String.init)
    }
}

private extension Unicode.Scalar {
    var isASCIILetter: Bool { ("a"..."z").contains(self) || ("A"..."Z").contains(self) }
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
    var isASCIIAlphanumeric: Bool { isASCIILetter || isASCIIDigit }
}

/// A port of Python's `difflib.SequenceMatcher` with no junk and no
/// "popular element" heuristic (`autojunk=False`), which is how the study
/// used it. Same longest-match rule, same tie-breaking, same opcodes, so the
/// projection splits a rewrite into edits exactly as it was measured.
struct SequenceMatcher<Element: Hashable> {
    enum Tag: Equatable { case equal, replace, delete, insert }

    struct Opcode: Equatable {
        let tag: Tag
        let a: Range<Int>
        let b: Range<Int>
    }

    let a: [Element]
    let b: [Element]
    private let b2j: [Element: [Int]]

    init(_ a: [Element], _ b: [Element]) {
        self.a = a
        self.b = b
        var index: [Element: [Int]] = [:]
        for (j, element) in b.enumerated() { index[element, default: []].append(j) }
        b2j = index
    }

    /// The longest matching block in a[alo..<ahi] and b[blo..<bhi]; of the
    /// longest, the one that starts earliest in a, then earliest in b.
    func longestMatch(_ alo: Int, _ ahi: Int, _ blo: Int, _ bhi: Int) -> (i: Int, j: Int, size: Int) {
        var besti = alo, bestj = blo, bestsize = 0
        var j2len: [Int: Int] = [:]
        for i in alo..<max(alo, ahi) {
            var newj2len: [Int: Int] = [:]
            for j in b2j[a[i]] ?? [] {
                if j < blo { continue }
                if j >= bhi { break }
                let k = (j2len[j - 1] ?? 0) + 1
                newj2len[j] = k
                if k > bestsize {
                    besti = i - k + 1
                    bestj = j - k + 1
                    bestsize = k
                }
            }
            j2len = newj2len
        }
        while besti > alo, bestj > blo, a[besti - 1] == b[bestj - 1] {
            besti -= 1
            bestj -= 1
            bestsize += 1
        }
        while besti + bestsize < ahi, bestj + bestsize < bhi, a[besti + bestsize] == b[bestj + bestsize] {
            bestsize += 1
        }
        return (besti, bestj, bestsize)
    }

    /// Non-adjacent matching blocks in order, ending with (count a, count b, 0).
    func matchingBlocks() -> [(i: Int, j: Int, size: Int)] {
        var queue = [(0, a.count, 0, b.count)]
        var blocks: [(i: Int, j: Int, size: Int)] = []
        while let (alo, ahi, blo, bhi) = queue.popLast() {
            let match = longestMatch(alo, ahi, blo, bhi)
            guard match.size > 0 else { continue }
            blocks.append(match)
            if alo < match.i, blo < match.j { queue.append((alo, match.i, blo, match.j)) }
            if match.i + match.size < ahi, match.j + match.size < bhi {
                queue.append((match.i + match.size, ahi, match.j + match.size, bhi))
            }
        }
        blocks.sort { ($0.i, $0.j, $0.size) < ($1.i, $1.j, $1.size) }
        var collapsed: [(i: Int, j: Int, size: Int)] = []
        var i1 = 0, j1 = 0, k1 = 0
        for block in blocks {
            if i1 + k1 == block.i, j1 + k1 == block.j {
                k1 += block.size
            } else {
                if k1 > 0 { collapsed.append((i1, j1, k1)) }
                (i1, j1, k1) = block
            }
        }
        if k1 > 0 { collapsed.append((i1, j1, k1)) }
        collapsed.append((a.count, b.count, 0))
        return collapsed
    }

    func opcodes() -> [Opcode] {
        var i = 0, j = 0
        var answer: [Opcode] = []
        for block in matchingBlocks() {
            let tag: Tag?
            if i < block.i, j < block.j { tag = .replace }
            else if i < block.i { tag = .delete }
            else if j < block.j { tag = .insert }
            else { tag = nil }
            if let tag { answer.append(Opcode(tag: tag, a: i..<block.i, b: j..<block.j)) }
            i = block.i + block.size
            j = block.j + block.size
            if block.size > 0 { answer.append(Opcode(tag: .equal, a: block.i..<i, b: block.j..<j)) }
        }
        return answer
    }

    /// 2 × matches / total length; 1 when both are empty.
    func ratio() -> Double {
        let total = a.count + b.count
        guard total > 0 else { return 1 }
        let matches = matchingBlocks().reduce(0) { $0 + $1.size }
        return 2 * Double(matches) / Double(total)
    }
}

extension SequenceMatcher where Element == Unicode.Scalar {
    /// Character-level similarity of two strings, as Python's
    /// `SequenceMatcher(a=x, b=y).ratio()` on `str`.
    static func ratio(_ x: String, _ y: String) -> Double {
        SequenceMatcher(Array(x.unicodeScalars), Array(y.unicodeScalars)).ratio()
    }
}
