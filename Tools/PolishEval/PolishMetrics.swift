import Foundation

/// The study's scoring (`textmetrics.py`, `score.py`), ported so that the
/// evaluation runs Jott's own Swift code end to end and prints numbers that
/// can be set beside the study's.
enum PolishMetrics {
    /// Word-level edit distance with its substitutions, deletions and insertions.
    static func editOps(_ a: [String], _ b: [String]) -> (distance: Int, substitutions: Int, deletions: Int, insertions: Int) {
        let n = a.count, m = b.count
        if n == 0 { return (m, 0, 0, m) }
        if m == 0 { return (n, 0, n, 0) }
        var previous = (0...m).map { (distance: $0, substitutions: 0, deletions: 0, insertions: $0) }
        for i in 1...n {
            var current = [(distance: i, substitutions: 0, deletions: i, insertions: 0)]
            current.reserveCapacity(m + 1)
            for j in 1...m {
                if a[i - 1] == b[j - 1] {
                    current.append(previous[j - 1])
                } else {
                    let s = previous[j - 1], d = previous[j], ins = current[j - 1]
                    // min() over (cost, tag) as Python orders the tuples: on a tie "d" < "i" < "s".
                    if d.distance <= ins.distance && d.distance <= s.distance {
                        current.append((d.distance + 1, d.substitutions, d.deletions + 1, d.insertions))
                    } else if ins.distance <= s.distance {
                        current.append((ins.distance + 1, ins.substitutions, ins.deletions, ins.insertions + 1))
                    } else {
                        current.append((s.distance + 1, s.substitutions + 1, s.deletions, s.insertions))
                    }
                }
            }
            previous = current
        }
        return previous[m]
    }

    /// Character edit distance over Unicode scalars (rapidfuzz's Levenshtein on `str`).
    static func levenshtein(_ x: String, _ y: String) -> Int {
        let a = Array(x.unicodeScalars), b = Array(y.unicodeScalars)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = Array(repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                current[j] = a[i - 1] == b[j - 1] ? previous[j - 1] : 1 + min(previous[j - 1], previous[j], current[j - 1])
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }

    /// (word, the punctuation class after it): "" none, "," for , ; :, "." for a sentence end or line break.
    static func punctuationTokens(_ text: String) -> [(word: String, mark: String)] {
        PolishText.wordMatches(in: PolishText.normalized(text)).map { match in
            var mark = ""
            if match.tail.contains("\n") { mark = "\n" }
            for character in match.tail {
                if ".?!".contains(character) {
                    mark = ["", ",", ":", ";"].contains(mark) ? "." : mark
                    break
                }
                if ",;:".contains(character), mark.isEmpty { mark = "," }
            }
            if mark == "\n" { mark = "." }
            return (match.word.lowercased(), mark)
        }
    }

    struct PunctuationCounts {
        var tp = 0, fp = 0, fn = 0, sentenceTP = 0, sentenceFP = 0, sentenceFN = 0
        static func + (l: Self, r: Self) -> Self {
            Self(tp: l.tp + r.tp, fp: l.fp + r.fp, fn: l.fn + r.fn, sentenceTP: l.sentenceTP + r.sentenceTP,
                 sentenceFP: l.sentenceFP + r.sentenceFP, sentenceFN: l.sentenceFN + r.sentenceFN)
        }
    }

    static func punctuation(_ hypothesis: String, _ reference: String) -> PunctuationCounts {
        let h = punctuationTokens(hypothesis), r = punctuationTokens(reference)
        var counts = PunctuationCounts()
        for block in SequenceMatcher(h.map(\.word), r.map(\.word)).matchingBlocks() {
            for k in 0..<block.size {
                let ph = h[block.i + k].mark, pr = r[block.j + k].mark
                if !ph.isEmpty, !pr.isEmpty, ph == pr { counts.tp += 1 }
                else if !ph.isEmpty, !pr.isEmpty { counts.fp += 1; counts.fn += 1 }
                else if !ph.isEmpty { counts.fp += 1 }
                else if !pr.isEmpty { counts.fn += 1 }
                let hs = ph == ".", rs = pr == "."
                if hs && rs { counts.sentenceTP += 1 } else if hs { counts.sentenceFP += 1 } else if rs { counts.sentenceFN += 1 }
            }
        }
        return counts
    }

    static func f1(_ tp: Int, _ fp: Int, _ fn: Int) -> Double {
        let p = tp + fp > 0 ? Double(tp) / Double(tp + fp) : 1
        let r = tp + fn > 0 ? Double(tp) / Double(tp + fn) : 1
        return p + r > 0 ? 2 * p * r / (p + r) : 0
    }

    /// Aligned words whose capitals match, and aligned words.
    static func caseAccuracy(_ hypothesis: String, _ reference: String) -> (ok: Int, total: Int) {
        let h = PolishText.casedWords(hypothesis), r = PolishText.casedWords(reference)
        var ok = 0, total = 0
        for block in SequenceMatcher(h.map { $0.lowercased() }, r.map { $0.lowercased() }).matchingBlocks() {
            for k in 0..<block.size {
                total += 1
                if h[block.i + k] == r[block.j + k] { ok += 1 }
            }
        }
        return (ok, total)
    }

    /// score.py's automatic meaning-error flags (the study then checked flagged rows by hand).
    static func meaningFlags(raw: String, hypothesis: String, target: String, glossary: Set<String>) -> [String] {
        let rw = PolishText.words(raw), hw = PolishText.words(hypothesis), tw = PolishText.words(target)
        guard !hw.isEmpty else { return ["empty"] }
        var flags: [String] = []
        if PolishText.negationCount(hw) != PolishText.negationCount(tw), PolishText.negationCount(hw) != PolishText.negationCount(rw) {
            flags.append("negation")
        }
        let hp = PolishText.joinedPool(hw, upTo: 2)
        let rawPool = PolishText.joinedPool(rw, upTo: 2)
        let ct = PolishText.content(tw)
        let missing = ct.filter { rawPool.contains($0) && !fuzzy($0, hp) }
        if Double(missing.count) >= max(2, 0.08 * Double(ct.count)) { flags.append("dropped") }
        let pool = rawPool.union(PolishText.joinedPool(tw, upTo: 2)).union(glossary)
        let ch = PolishText.content(hw)
        let invented = ch.filter { !fuzzy($0, pool) }
        if Double(invented.count) >= max(2, 0.08 * Double(max(1, ch.count))) { flags.append("invented") }
        if tw.count >= 3, Double(hw.count) > 1.5 * Double(tw.count) + 3 || Double(hw.count) < 0.6 * Double(tw.count) - 2 {
            flags.append("length")
        }
        return flags
    }

    private static func fuzzy(_ word: String, _ pool: Set<String>) -> Bool {
        if pool.contains(word) { return true }
        let length = word.unicodeScalars.count
        return pool.contains { abs($0.unicodeScalars.count - length) <= 3 && SequenceMatcher.ratio(word, $0) >= 0.8 }
    }

    static func collapsedSpaces(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    /// One system's scores over a set of rows.
    struct Summary {
        var rows = 0
        var cerSum = 0.0, characterEdits = 0, characters = 0
        var werSum = 0.0, wordEdits = 0, words = 0
        var exact = 0, wordExact = 0, near = 0
        var punctuation = PunctuationCounts()
        var caseOK = 0, caseTotal = 0
        var flags: [String: Int] = [:]
        var flaggedRows = 0

        mutating func add(raw: String, hypothesis: String, target: String, glossary: Set<String>) -> [String] {
            rows += 1
            let hw = PolishText.words(hypothesis), tw = PolishText.words(target)
            let distance = PolishMetrics.editOps(hw, tw).distance
            wordEdits += distance; words += tw.count
            werSum += Double(distance) / Double(max(1, tw.count))
            let h = collapsedSpaces(hypothesis), t = collapsedSpaces(target)
            if h == t { exact += 1 }
            if hw == tw { wordExact += 1 }
            if distance <= 2 { near += 1 }
            let cd = levenshtein(h, t)
            characterEdits += cd; characters += t.unicodeScalars.count
            cerSum += Double(cd) / Double(max(1, t.unicodeScalars.count))
            punctuation = punctuation + PolishMetrics.punctuation(hypothesis, target)
            let c = caseAccuracy(hypothesis, target)
            caseOK += c.ok; caseTotal += c.total
            let rowFlags = PolishMetrics.meaningFlags(raw: raw, hypothesis: hypothesis, target: target, glossary: glossary)
            if !rowFlags.isEmpty { flaggedRows += 1 }
            for flag in rowFlags { flags[flag, default: 0] += 1 }
            return rowFlags
        }

        func line(_ name: String) -> String {
            let n = Double(max(1, rows))
            let flagText = flags.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
            let label = name.padding(toLength: max(22, name.count), withPad: " ", startingAt: 0)
            return label + String(format: " CERmac %.4f CERmic %.4f WERmac %.4f exact %.3f wexact %.3f near %.3f pF1 %.3f sF1 %.3f case %.3f flagged %d%@",
                          cerSum / n, Double(characterEdits) / Double(max(1, characters)), werSum / n,
                          Double(exact) / n, Double(wordExact) / n, Double(near) / n,
                          PolishMetrics.f1(punctuation.tp, punctuation.fp, punctuation.fn),
                          PolishMetrics.f1(punctuation.sentenceTP, punctuation.sentenceFP, punctuation.sentenceFN),
                          Double(caseOK) / Double(max(1, caseTotal)), flaggedRows, flagText.isEmpty ? "" : " (\(flagText))")
        }
    }

    // MARK: - Formatting

    /// What WER cannot see (it is lower case with punctuation stripped):
    /// line breaks and lists, commas and the first letter's case, against
    /// the target.
    struct Formatting {
        var rows = 0
        var lineBreaksAgree = 0, listsAgree = 0, firstCaseAgree = 0, firstCaseRows = 0
        var hypothesisCommas = 0, targetCommas = 0, hypothesisWords = 0, targetWords = 0
        /// Commas after a word the target writes with no mark after it.
        var strayCommas = 0

        mutating func add(hypothesis: String, target: String) {
            guard !target.isEmpty else { return }
            rows += 1
            if hypothesis.contains("\n") == target.contains("\n") { lineBreaksAgree += 1 }
            if Formatting.isList(hypothesis) == Formatting.isList(target) { listsAgree += 1 }
            if let h = hypothesis.first(where: \.isLetter), let t = target.first(where: \.isLetter) {
                firstCaseRows += 1
                if h.isUppercase == t.isUppercase { firstCaseAgree += 1 }
            }
            hypothesisCommas += hypothesis.filter { $0 == "," }.count
            targetCommas += target.filter { $0 == "," }.count
            hypothesisWords += PolishText.words(hypothesis).count
            targetWords += PolishText.words(target).count
            let h = PolishMetrics.punctuationTokens(hypothesis), r = PolishMetrics.punctuationTokens(target)
            for block in SequenceMatcher(h.map(\.word), r.map(\.word)).matchingBlocks() {
                for k in 0..<block.size where h[block.i + k].mark == "," && r[block.j + k].mark.isEmpty { strayCommas += 1 }
            }
        }

        /// Two or more lines that start like list items ("- ", "• ", "1. ").
        static func isList(_ text: String) -> Bool {
            text.split(whereSeparator: \.isNewline).filter {
                $0.trimmingCharacters(in: .whitespaces).range(of: #"^([-•*]|\d+[.)])\s"#, options: .regularExpression) != nil
            }.count >= 2
        }

        func line(_ name: String) -> String {
            let n = Double(max(1, rows))
            let label = name.padding(toLength: max(22, name.count), withPad: " ", startingAt: 0)
            return label + String(format: " line breaks agree %.3f lists agree %.3f first letter agrees %.3f commas/100w %.1f (target %.1f) stray commas %d",
                                  Double(lineBreaksAgree) / n, Double(listsAgree) / n,
                                  Double(firstCaseAgree) / Double(max(1, firstCaseRows)),
                                  100 * Double(hypothesisCommas) / Double(max(1, hypothesisWords)),
                                  100 * Double(targetCommas) / Double(max(1, targetWords)), strayCommas)
        }
    }

    /// Messages written on request ("respond", "tell her…"): how often one
    /// was written, how often nothing was, its length against what the user
    /// really sent (the target) and its surface habits. And, for ordinary
    /// dictations, how often the model took one for a request (a mistake).
    struct Replies {
        var requests = 0, composed = 0, notComposed = 0, typedRequest = 0
        var dictations = 0, dictationsComposed = 0, dictationsNotComposed = 0
        var whyNot: [String: Int] = [:]
        var words: [Int] = [], targetWords: [Int] = []
        var texting = Texting()
        var targetTexting = Texting()
        var milliseconds: [Double] = []

        mutating func add(outcome: PolishStep.Outcome, typed: String, target: String, isRequest: Bool, milliseconds ms: Double) {
            let wrote = outcome == .composed
            var notWritten: String?
            if case .notComposed(let why) = outcome { notWritten = why }
            guard isRequest else {
                dictations += 1
                if wrote { dictationsComposed += 1 }
                if notWritten != nil { dictationsNotComposed += 1 }
                return
            }
            requests += 1
            if !target.isEmpty { targetWords.append(PolishText.words(target).count); targetTexting.add(target) }
            if wrote {
                composed += 1
                words.append(PolishText.words(typed).count)
                texting.add(typed)
                milliseconds.append(ms)
            } else if let notWritten {
                self.notComposed += 1
                whyNot[notWritten, default: 0] += 1
            } else {
                typedRequest += 1  // the request was typed as dictation
            }
        }

        func lines() -> [String] {
            var lines: [String] = []
            if requests > 0 {
                let n = Double(requests)
                let why = whyNot.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
                lines.append(String(format: "requests: %d; wrote a reply %d (%.0f%%), wrote nothing %d, typed as dictation %d",
                                    requests, composed, 100 * Double(composed) / n, notComposed, typedRequest)
                             + (why.isEmpty ? "" : " (nothing: \(why))"))
                lines.append(String(format: "replies: median %.1f words (the user's %.1f), p90 %.0f; median %.0f ms, p90 %.0f ms",
                                    Self.percentile(words.map(Double.init), 0.5), Self.percentile(targetWords.map(Double.init), 0.5),
                                    Self.percentile(words.map(Double.init), 0.9), Self.percentile(milliseconds, 0.5),
                                    Self.percentile(milliseconds, 0.9)))
                lines.append(texting.line("replies written"))
                lines.append(targetTexting.line("the user's replies"))
            }
            if dictations > 0 {
                lines.append("dictations taken for a request: \(dictationsComposed) of \(dictations) written as a reply, \(dictationsNotComposed) typed nothing")
            }
            return lines
        }

        /// A median of an even count is the mean of the middle two.
        static func percentile(_ values: [Double], _ p: Double) -> Double {
            let sorted = values.sorted()
            guard !sorted.isEmpty else { return 0 }
            if p == 0.5, sorted.count % 2 == 0 { return (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2 }
            return sorted[min(sorted.count - 1, Int(p * Double(sorted.count)))]
        }
    }

    /// Personal messages as the texting fingerprint counts them: how many
    /// have a comma, how many start with a capital (of those that start with
    /// a letter, not counting "I"), how many end with a full stop, and dashes.
    struct Texting {
        var rows = 0, withComma = 0, letterStarts = 0, capitalStarts = 0, fullStops = 0, dashes = 0, semicolons = 0

        mutating func add(_ text: String) {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            rows += 1
            if text.contains(",") { withComma += 1 }
            if text.contains("\u{2014}") || text.contains("\u{2013}") { dashes += 1 }
            if text.contains(";") { semicolons += 1 }
            if text.hasSuffix("."), !text.hasSuffix("..") { fullStops += 1 }
            let first = text.prefix { !$0.isWhitespace }.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            if text.first?.isLetter == true, !["i", "i'm", "i'll", "i'd", "i've"].contains(first.filter { $0.isLetter || $0 == "'" }) {
                letterStarts += 1
                if text.first?.isUppercase == true { capitalStarts += 1 }
            }
        }

        func line(_ name: String) -> String {
            let n = Double(max(1, rows))
            return name + String(format: ": %d rows, with a comma %.1f%%, capital start %.1f%%, final full stop %.1f%%, with a dash %d, with a semicolon %d",
                                 rows, 100 * Double(withComma) / n,
                                 100 * Double(capitalStarts) / Double(max(1, letterStarts)), 100 * Double(fullStops) / n,
                                 dashes, semicolons)
        }
    }
}
