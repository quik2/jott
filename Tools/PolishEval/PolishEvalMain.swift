import Darwin
import Foundation

/// Runs Jot's real Polish code (rules, the in-process model, the projection
/// and the guard) over a JSONL file of {"raw": ..., "target": ...} lines and
/// prints the study's scores for the raw text, the rule-cleaned text, the
/// model's unchecked reply and what Jot would type. `make polish-eval`.
///
///   PolishEval --model <gguf> [--draft <gguf>] --input <jsonl> [--glossary <file>]
///              [--out <jsonl>] [--limit N] [--chunk N] [--draft-max N]
///   PolishEval --model <gguf> [--draft <gguf>] --latency <jsonl> [--repeat N]
///
/// Without --context every row is polished as the study did it: the full
/// edit level, no profile instructions. With --context each row uses the
/// profile for its "app" (a bundle identifier), as Jot would for that app,
/// and the scores are also printed per profile.
///
/// The repository holds no dictations: the input path is an argument. Text
/// is printed only with --show (for a synthetic file such as the trap set).
@main
struct PolishEvalMain {
    struct Row: Decodable {
        let id: String?
        let raw: String
        let target: String?
        /// The bundle identifier of the app the text went to, when known.
        let app: String?
    }

    static func main() {
        var arguments = Array(CommandLine.arguments.dropFirst())
        var options: [String: String] = [:]
        var flags: Set<String> = []
        while !arguments.isEmpty {
            let argument = arguments.removeFirst()
            if ["--show", "--no-draft", "--context"].contains(argument) { flags.insert(argument); continue }
            guard argument.hasPrefix("--"), !arguments.isEmpty else { usage() }
            options[argument] = arguments.removeFirst()
        }
        // --rescore: run the projection and the guard again over the replies
        // a previous run saved with --out, without the model.
        var saved: [String: String] = [:]
        if let path = options["--rescore"] {
            for line in (try? String(contentsOfFile: path, encoding: .utf8))?.split(whereSeparator: \.isNewline) ?? [] {
                if let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                   let id = object["id"] as? String, let reply = object["reply"] as? String { saved[id] = reply }
            }
        }
        let rescoring = options["--rescore"] != nil
        guard rescoring || options["--model"] != nil else { usage() }
        let modelPath = options["--model"] ?? ""
        let draftPath = flags.contains("--no-draft") ? nil : options["--draft"]
        let glossary = options["--glossary"].map(readLines) ?? []
        var llamaOptions = PolishLlama.Options()
        if let value = options["--draft-max"].flatMap(Int.init) { llamaOptions.draftMax = value }
        let chunkWords = options["--chunk"].flatMap(Int.init) ?? PolishPrompt.chunkWords

        let loadStart = DispatchTime.now()
        let llama: PolishLlama?
        if rescoring {
            llama = nil
        } else {
            do {
                llama = try PolishLlama(
                    files: PolishLlama.Files(model: URL(fileURLWithPath: modelPath), draft: draftPath.map { URL(fileURLWithPath: $0) }),
                    options: llamaOptions)
            } catch {
                fail("model load failed: \(error)")
            }
        }
        let loadMs = DictationTimings.milliseconds(since: loadStart)
        if let llama {
            let primeStart = DispatchTime.now()
            do { try llama.prime(PolishPrompt.prefix(glossary: glossary)) } catch { fail("prime failed: \(error)") }
            let primeMs = DictationTimings.milliseconds(since: primeStart)
            print(String(format: "model load %.0f ms, instructions %.0f ms, speculative %@, footprint %.0f MB",
                         loadMs, primeMs, llama.speculative ? "yes" : "no", peakFootprintMB()))
        }

        if let latencyPath = options["--latency"], let llama {
            latency(llama: llama, rows: readRows(latencyPath), glossary: glossary, repeats: options["--repeat"].flatMap(Int.init) ?? 3)
            return
        }
        guard let inputPath = options["--input"] else { usage() }
        var rows = readRows(inputPath)
        if let limit = options["--limit"].flatMap(Int.init) { rows = Array(rows.prefix(limit)) }
        let output = options["--out"].map { path -> FileHandle in
            FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
            return FileHandle(forWritingAtPath: path)!
        }

        let byContext = flags.contains("--context")
        var perProfile: [String: (rules: PolishMetrics.Summary, final: PolishMetrics.Summary, wordsChanged: Int, words: Int, sameWords: Int)] = [:]
        var raw = PolishMetrics.Summary(), rules = PolishMetrics.Summary()
        var unchecked = PolishMetrics.Summary(), final = PolishMetrics.Summary()
        var rejections: [String: Int] = [:]
        var latencies: [String: [Double]] = [:]
        var stats = PolishLlama.Stats()
        let glossaryWords = Set(glossary.flatMap(PolishText.words))
        for (index, row) in rows.enumerated() {
            let target = row.target ?? ""
            let input = RuleCleanup.clean(row.raw.trimmingCharacters(in: .whitespacesAndNewlines))
            let profileID = byContext ? PolishProfiles.id(forBundleIdentifier: row.app) : "study"
            let profile = byContext ? PolishProfiles.profile(forBundleIdentifier: row.app)
                : PolishProfile(editLevel: .full, instructions: "", lowercaseStart: false, dropFinalPeriod: false)
            let started = DispatchTime.now()
            var replies: [String] = []
            var failed = false
            let pieces = (chunkWords > 0 ? PolishPrompt.chunks(input, maxWords: chunkWords) : [input]).filter { !$0.isEmpty }
            if rescoring {
                replies = [PolishPrompt.cleanedReply(saved[row.id ?? String(index)] ?? "")]
            } else if let llama, profile.editLevel != .none {
              for piece in pieces {
                do {
                    let reply = try llama.reply(
                        to: PolishPrompt.request(piece, instructions: profile.instructions),
                        maxTokens: PolishPrompt.maxReplyTokens(for: piece), stats: &stats)
                    replies.append(PolishPrompt.cleanedReply(reply ?? ""))
                } catch {
                    failed = true
                }
              }
            }
            let reply = rescoring ? replies[0] : PolishPrompt.joinReplies(pieces: pieces, replies: replies)
            var result = input.isEmpty || failed
                ? PolishStep.Result(text: input, outcome: .skipped(failed ? .failed : .nothing), protected: [])
                : profile.editLevel == .none ? PolishStep.Result(text: input, outcome: .skipped(.rulesOnly), protected: [])
                : PolishStep.finish(input: input, reply: reply, glossary: glossary, protectedTexts: [], inputProtected: [],
                                    level: profile.editLevel == .full ? .full : .light)
            if byContext {
                // What is typed: the profile's switches go through the Style rules last, as in the app.
                let styled = StyleRules.apply(PolishProfiles.style(of: profile), to: result.text, dictionary: glossary,
                                              protected: result.protected)
                result = PolishStep.Result(text: styled, outcome: result.outcome, protected: result.protected)
            }
            let milliseconds = DictationTimings.milliseconds(since: started)
            let words = PolishText.words(row.raw).count
            latencies[words <= 20 ? "s" : words <= 80 ? "m" : "l", default: []].append(milliseconds)
            if case .fellBack(let why) = result.outcome { rejections[why.rawValue, default: 0] += 1 }
            if case .skipped(let why) = result.outcome { rejections["skipped " + why.rawValue, default: 0] += 1 }

            _ = raw.add(raw: row.raw, hypothesis: row.raw, target: target, glossary: glossaryWords)
            _ = rules.add(raw: row.raw, hypothesis: input, target: target, glossary: glossaryWords)
            _ = unchecked.add(raw: row.raw, hypothesis: reply, target: target, glossary: glossaryWords)
            let rowFlags = final.add(raw: row.raw, hypothesis: result.text, target: target, glossary: glossaryWords)
            if byContext {
                var entry = perProfile[profileID] ?? (PolishMetrics.Summary(), PolishMetrics.Summary(), 0, 0, 0)
                _ = entry.rules.add(raw: row.raw, hypothesis: input, target: target, glossary: glossaryWords)
                _ = entry.final.add(raw: row.raw, hypothesis: result.text, target: target, glossary: glossaryWords)
                // Words changed beyond punctuation and capitals, against the rule-cleaned input.
                let before = PolishText.words(input), after = PolishText.words(result.text)
                entry.wordsChanged += PolishMetrics.editOps(after, before).distance
                entry.words += before.count
                if before == after { entry.sameWords += 1 }
                perProfile[profileID] = entry
            }
            if flags.contains("--show") {
                print("--- \(row.id ?? String(index))  \(PolishStep.summary(result.outcome, milliseconds: milliseconds))\(rowFlags.isEmpty ? "" : "  flags: \(rowFlags.joined(separator: ","))")")
                print("in:     \(input)\nreply:  \(reply)\nfinal:  \(result.text)\ntarget: \(target)")
            }
            if let output {
                let record: [String: Any] = [
                    "id": row.id ?? String(index), "input": input, "reply": reply, "final": result.text,
                    "outcome": PolishStep.summary(result.outcome, milliseconds: milliseconds), "ms": milliseconds,
                    "flags": rowFlags,
                ]
                output.write(try! JSONSerialization.data(withJSONObject: record) + Data("\n".utf8))
            }
            if !flags.contains("--show"), (index + 1) % 25 == 0 {
                FileHandle.standardError.write(Data("\(index + 1)/\(rows.count)\n".utf8))
            }
        }
        print(raw.line("raw"))
        print(rules.line("rules"))
        print(unchecked.line("model, unchecked"))
        print(final.line("polish (typed)"))
        for (id, entry) in perProfile.sorted(by: { $0.key < $1.key }) {
            print("-- profile \(id) (\(entry.final.rows) rows): words changed beyond punctuation and capitals \(entry.wordsChanged) of \(entry.words) (\(String(format: "%.1f", 100 * Double(entry.wordsChanged) / Double(max(1, entry.words))))%), rows with the same words \(entry.sameWords)")
            print(entry.rules.line("   rules"))
            print(entry.final.line("   polish (typed)"))
        }
        let fellBack = rejections.filter { !$0.key.hasPrefix("skipped") }.values.reduce(0, +)
        print("fell back \(fellBack) of \(rows.count): \(rejections.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
        for bucket in ["s", "m", "l"] {
            guard let values = latencies[bucket], !values.isEmpty else { continue }
            let label = ["s": "<=20 words", "m": "21-80 words", "l": ">80 words"][bucket]!
            print(String(format: "latency %@: n %d, median %.0f ms, p90 %.0f ms, max %.0f ms",
                         label, values.count, percentile(values, 0.5), percentile(values, 0.9), values.max() ?? 0))
        }
        print(String(format: "drafts accepted %d of %d (%.0f%%), reply tokens %d, prefill %.0f ms, generation %.0f ms (%.1f tokens/s), peak footprint %.0f MB",
                     stats.acceptedDrafts, stats.drafted, 100 * Double(stats.acceptedDrafts) / Double(max(1, stats.drafted)),
                     stats.replyTokens, stats.prefillMs, stats.generateMs,
                     Double(stats.replyTokens) / max(0.001, stats.generateMs / 1000), peakFootprintMB()))
    }

    /// Times each row `repeats` times, warm (the instructions already processed).
    static func latency(llama: PolishLlama, rows: [Row], glossary: [String], repeats: Int) {
        for (index, row) in rows.enumerated() {
            let input = RuleCleanup.clean(row.raw)
            var times: [Double] = []
            var stats = PolishLlama.Stats()
            for _ in 0..<max(1, repeats) {
                let started = DispatchTime.now()
                for chunk in PolishPrompt.chunks(input) {
                    _ = try? llama.reply(to: PolishPrompt.request(chunk), maxTokens: PolishPrompt.maxReplyTokens(for: chunk), stats: &stats)
                }
                times.append(DictationTimings.milliseconds(since: started))
            }
            print(String(format: "%@ %d words: median %.0f ms (runs %@), %.1f tokens/s, drafts accepted %.0f%%",
                         row.id ?? String(index), PolishText.words(row.raw).count, percentile(times, 0.5),
                         times.map { String(format: "%.0f", $0) }.joined(separator: " "),
                         Double(stats.replyTokens) / max(0.001, stats.generateMs / 1000),
                         100 * Double(stats.acceptedDrafts) / Double(max(1, stats.drafted))))
        }
        print(String(format: "peak footprint %.0f MB", peakFootprintMB()))
    }

    static func percentile(_ values: [Double], _ p: Double) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted[min(sorted.count - 1, Int(p * Double(sorted.count)))]
    }

    /// The process's peak physical footprint (what Activity Monitor calls memory).
    static func peakFootprintMB() -> Double {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        return status == 0 ? Double(info.ri_lifetime_max_phys_footprint) / 1_048_576 : 0
    }

    static func readRows(_ path: String) -> [Row] {
        guard let data = FileManager.default.contents(atPath: path), let text = String(data: data, encoding: .utf8) else {
            fail("cannot read \(path)")
        }
        return text.split(whereSeparator: \.isNewline).compactMap { try? JSONDecoder().decode(Row.self, from: Data($0.utf8)) }
    }

    static func readLines(_ path: String) -> [String] {
        (try? String(contentsOfFile: path, encoding: .utf8))?
            .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } ?? []
    }

    static func usage() -> Never {
        fail("usage: PolishEval --model <gguf> [--draft <gguf>] (--input <jsonl> | --latency <jsonl>) [--glossary <file>] [--out <jsonl>] [--limit N] [--chunk N] [--draft-max N] [--repeat N] [--no-draft] [--show]")
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }
}
