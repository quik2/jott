import Darwin
import Foundation
import FoundationModels

/// Runs Jot's real Polish code (rules, the context, the in-process model and
/// the guard) over a JSONL file and prints the
/// study's scores for the raw text, the rule-cleaned text, the model's
/// reply and what Jot would type. `make polish-eval`.
///
///   PolishEval --model <gguf> [--draft <gguf>] --input <jsonl> [--glossary <file>]
///              [--out <jsonl>] [--limit N] [--chunk N] [--draft-max N] [--context-length N]
///              [--no-screen] [--no-past] [--no-lookup] [--lookup-count N] [--lookup-ngram A-B]
///              [--no-lead] [--deadline F [--large]] [--template chatml] [--show]
///   PolishEval --apple --input <jsonl> ...    (Apple's on-device model, for comparison)
///   PolishEval --rescore <out.jsonl> --input <jsonl>   (the guard again over saved replies)
///
/// Each line: {"raw", "target", "app" (a bundle identifier), "screen":
/// {"app", "title", "names", "conversation", "draft", "selection"}, "past":
/// [earlier texts typed into the same app, newest first]}. Every field but
/// "raw" may be missing. The context is built as the app builds it: the
/// profile's setting, the screen hint, and the past texts most like the
/// dictation (`PastWriting`, with the on-device sentence embedding).
///
/// The repository holds no dictations: the input path is an argument. Text
/// is printed only with --show (for a synthetic file such as the trap set).
@main
struct PolishEvalMain {
    struct Screen: Decodable {
        let app: String?
        let title: String?
        let names: [String]?
        let conversation: String?
        let draft: String?
        let selection: String?
    }

    struct Row: Decodable {
        let id: String?
        let raw: String
        let target: String?
        let app: String?
        let screen: Screen?
        let past: [String]?
        /// For acceptance rows (the site's demos): text the result must
        /// contain (exactly), and words or phrases it must not (any case, whole words).
        let must: [String]?
        let must_not: [String]?
    }

    /// The acceptance check of one row: what is missing and what is there that must not be.
    static func acceptance(_ text: String, _ row: Row) -> [String] {
        var problems = (row.must ?? []).filter { !text.contains($0) }.map { "missing \"\($0)\"" }
        // Punctuation does not save a phrase that must go ("no, sorry" is "no sorry").
        let bare = text.replacingOccurrences(of: "[,.;:!?\u{2014}-]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: " +", with: " ", options: .regularExpression)
        for phrase in row.must_not ?? [] {
            let pattern = "(?<![A-Za-z0-9])" + NSRegularExpression.escapedPattern(for: phrase) + "(?![A-Za-z0-9])"
            if bare.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil {
                problems.append("has \"\(phrase)\"")
            }
        }
        return problems
    }

    static func main() {
        var arguments = Array(CommandLine.arguments.dropFirst())
        var options: [String: String] = [:]
        var flags: Set<String> = []
        while !arguments.isEmpty {
            let argument = arguments.removeFirst()
            if ["--show", "--no-draft", "--no-screen", "--no-past", "--apple", "--no-lookup", "--no-lead", "--large"].contains(argument) {
                flags.insert(argument)
                continue
            }
            guard argument.hasPrefix("--"), !arguments.isEmpty else { usage() }
            options[argument] = arguments.removeFirst()
        }
        var saved: [String: String] = [:]
        if let path = options["--rescore"] {
            for line in (try? String(contentsOfFile: path, encoding: .utf8))?.split(whereSeparator: \.isNewline) ?? [] {
                if let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                   let id = object["id"] as? String, let reply = object["reply"] as? String { saved[id] = reply }
            }
        }
        let rescoring = options["--rescore"] != nil
        let apple = flags.contains("--apple")
        guard rescoring || apple || options["--model"] != nil else { usage() }
        let glossary = options["--glossary"].map(readLines) ?? []
        let chatML = options["--template"] == "chatml"
        var llamaOptions = PolishLlama.Options()
        if let value = options["--draft-max"].flatMap(Int.init) { llamaOptions.draftMax = value }
        if let value = options["--context-length"].flatMap(UInt32.init) { llamaOptions.contextLength = value }
        if flags.contains("--no-lookup") { llamaOptions.lookup = nil }
        if let value = options["--lookup-count"].flatMap(Int.init) { llamaOptions.lookup?.count = value }
        if let value = options["--lookup-ngram"] {
            // "3" or "2-3": the n-gram lengths tried, longest first.
            let bounds = value.split(separator: "-").compactMap { Int($0) }
            if let low = bounds.first { llamaOptions.lookup?.shortest = low; llamaOptions.lookup?.longest = bounds.last ?? low }
        }

        let chunkWords = options["--chunk"].flatMap(Int.init) ?? PolishPrompt.chunkWords
        // --deadline F: give each row F times the app's deadline (Max's with
        // --large), as the app
        // does: a piece that cannot make it stops early and the pieces done are kept.
        let deadlineScale = options["--deadline"].flatMap(Double.init)
        var late = 0, partly = 0, gaveUpEarlyMs: [Double] = []

        var llama: PolishLlama?
        if !rescoring, !apple, let modelPath = options["--model"] {
            let draftPath = flags.contains("--no-draft") ? nil : options["--draft"]
            let loadStart = DispatchTime.now()
            do {
                llama = try PolishLlama(
                    files: PolishLlama.Files(model: URL(fileURLWithPath: modelPath), draft: draftPath.map { URL(fileURLWithPath: $0) }),
                    options: llamaOptions)
            } catch {
                fail("model load failed: \(error)")
            }
            let loadMs = DictationTimings.milliseconds(since: loadStart)
            let primeStart = DispatchTime.now()
            let prefix = template(PolishPrompt.prefix(glossary: glossary), chatML: chatML)
            do { try llama?.prime(prefix) } catch { fail("prime failed: \(error)") }
            print(String(format: "model load %.0f ms, instructions %.0f ms, speculative %@, footprint %.0f MB",
                         loadMs, DictationTimings.milliseconds(since: primeStart), llama?.speculative == true ? "yes" : "no",
                         peakFootprintMB()))
        }
        let appleModel = apple ? AppleModel(glossary: glossary) : nil
        if apple, appleModel == nil { fail("Apple's on-device model is not available on this Mac") }

        guard let inputPath = options["--input"] else { usage() }
        var rows = readRows(inputPath)
        if let limit = options["--limit"].flatMap(Int.init) { rows = Array(rows.prefix(limit)) }
        let output = options["--out"].map { path -> FileHandle in
            FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
            return FileHandle(forWritingAtPath: path)!
        }

        let pastLibrary = PastWritingLibrary(embedder: { embedder })
        var perProfile: [String: (rules: PolishMetrics.Summary, final: PolishMetrics.Summary)] = [:]
        var raw = PolishMetrics.Summary(), rules = PolishMetrics.Summary()
        var unchecked = PolishMetrics.Summary(), final = PolishMetrics.Summary()
        var rejections: [String: Int] = [:]
        var latencies: [String: [Double]] = [:]
        /// Per length bucket, each row's time split: prefill, generation and the rest.
        var splits: [String: [(prefill: Double, generate: Double, other: Double, tokens: Int, drafted: Int, accepted: Int)]] = [:]
        var contextMs: [Double] = []
        var stats = PolishLlama.Stats()
        var wordsChanged = 0, inputWordCount = 0, rowsWithPast = 0, rowsWithScreen = 0
        var accepted = 0, acceptanceRows = 0
        let glossaryWords = Set(glossary.flatMap(PolishText.words))
        for (index, row) in rows.enumerated() {
            let id = row.id ?? String(index)
            let target = row.target ?? ""
            let input = RuleCleanup.clean(row.raw.trimmingCharacters(in: .whitespacesAndNewlines))
            let profileID = PolishProfiles.id(forBundleIdentifier: row.app)
            let profile = PolishProfiles.profile(forBundleIdentifier: row.app)

            // The context, as the app builds it (picking the past texts is
            // timed: in the app the history's vectors are made while the
            // user speaks, so a dictation pays for its own text only).
            var context = PolishPrompt.Context(appName: row.screen?.app ?? "", setting: profile.setting)
            if !flags.contains("--no-screen"), let screen = row.screen {
                let hint = PolishPrompt.ScreenHint(
                    windowTitle: screen.title ?? "", names: Array((screen.names ?? []).prefix(ScreenContextPrompt.maxNames)),
                    conversation: ScreenContextPrompt.tail(screen.conversation ?? "", ScreenContextPrompt.maxConversationCharacters),
                    draft: ScreenContextPrompt.tail(screen.draft ?? "", ScreenContextPrompt.maxDraftCharacters),
                    selection: String((screen.selection ?? "").prefix(ScreenContextPrompt.maxSelectionCharacters)))
                if PolishPrompt.contextBlock(PolishPrompt.Context(screen: hint)) != nil {
                    context.screen = hint
                    rowsWithScreen += 1
                }
            }
            if !flags.contains("--no-past"), let past = row.past, !past.isEmpty {
                let candidates = past.prefix(PastWriting.maxCandidates).enumerated()
                    .map { PastWriting.Candidate(id: "\(id)-\($0.offset)-\($0.element.count)", text: $0.element) }
                pastLibrary.warm(Array(candidates))
                let queryStart = DispatchTime.now()
                context.ownWriting = pastLibrary.examples(for: input, from: Array(candidates))
                contextMs.append(DictationTimings.milliseconds(since: queryStart))
                if !context.ownWriting.isEmpty { rowsWithPast += 1 }
            }

            // As in the app, the start of the request (the context but the
            // texts picked for being like the dictation) is processed while
            // the user speaks, before Polish's time starts.
            if let llama, !flags.contains("--no-lead"), !input.isEmpty {
                var known = context
                known.ownWriting = []
                do { try llama.prepare(template(PolishPrompt.lead(known), chatML: chatML)) } catch { fail("prepare failed: \(error)") }
            }
            let started = DispatchTime.now()
            let statsBefore = stats
            var replies: [String] = []
            var failed = false
            let pieces = (chunkWords > 0 ? PolishPrompt.chunks(input, maxWords: chunkWords) : [input]).filter { !$0.isEmpty }
            if rescoring {
                replies = [PolishPrompt.cleanedReply(saved[id] ?? "")]
            } else if let appleModel {
                for piece in pieces {
                    switch appleModel.reply(to: piece, context: context) {
                    case .success(let text): replies.append(PolishPrompt.cleanedReply(text))
                    case .failure(let why):
                        rejections["apple " + why, default: 0] += 1
                        failed = true
                    }
                }
            } else if let llama {
                let seconds = deadlineScale.map { $0 * PolishStep.deadline(words: PolishText.words(input).count,
                                                                            large: flags.contains("--large")) }
                let deadline = seconds.map { started + $0 }
                for piece in pieces {
                    do {
                        let reply = try llama.reply(
                            to: template(PolishPrompt.request(piece, context: context), chatML: chatML),
                            maxTokens: PolishPrompt.maxReplyTokens(for: piece), deadline: deadline, stats: &stats)
                        guard let reply else {
                            let left = Double(deadline!.uptimeNanoseconds) / 1e6 - Double(DispatchTime.now().uptimeNanoseconds) / 1e6
                            gaveUpEarlyMs.append(max(0, left))
                            break
                        }
                        replies.append(PolishPrompt.cleanedReply(reply))
                    } catch {
                        failed = true
                    }
                }
                if replies.isEmpty, deadline != nil, !failed { late += 1 }
                else if replies.count < pieces.count, !failed { partly += 1; replies += pieces.dropFirst(replies.count) }
            }
            let reply = rescoring ? replies[0] : PolishPrompt.joinReplies(pieces: pieces, replies: replies)
            let result = input.isEmpty || failed
                ? PolishStep.Result(text: input, outcome: .skipped(failed ? .failed : .nothing), protected: [])
                : PolishStep.finish(input: input, reply: reply, protectedTexts: [], inputProtected: [],
                                    keepsCode: profile.showsCode)
            let milliseconds = DictationTimings.milliseconds(since: started)
            let words = PolishText.words(row.raw).count
            let bucket = words <= 20 ? "s" : words <= 80 ? "m" : "l"
            latencies[bucket, default: []].append(milliseconds)
            let rowPrefill = stats.prefillMs - statsBefore.prefillMs, rowGenerate = stats.generateMs - statsBefore.generateMs
            let rowDrafted = stats.drafted - statsBefore.drafted, rowAccepted = stats.acceptedDrafts - statsBefore.acceptedDrafts
            let rowTokens = stats.replyTokens - statsBefore.replyTokens
            splits[bucket, default: []].append((rowPrefill, rowGenerate, max(0, milliseconds - rowPrefill - rowGenerate),
                                                rowTokens, rowDrafted, rowAccepted))
            if case .fellBack(let why) = result.outcome { rejections[why.rawValue, default: 0] += 1 }
            if case .skipped(let why) = result.outcome { rejections["skipped " + why.rawValue, default: 0] += 1 }

            _ = raw.add(raw: row.raw, hypothesis: row.raw, target: target, glossary: glossaryWords)
            _ = rules.add(raw: row.raw, hypothesis: input, target: target, glossary: glossaryWords)
            _ = unchecked.add(raw: row.raw, hypothesis: reply.isEmpty ? input : reply, target: target, glossary: glossaryWords)
            let rowFlags = final.add(raw: row.raw, hypothesis: result.text, target: target, glossary: glossaryWords)
            var entry = perProfile[profileID] ?? (PolishMetrics.Summary(), PolishMetrics.Summary())
            _ = entry.rules.add(raw: row.raw, hypothesis: input, target: target, glossary: glossaryWords)
            _ = entry.final.add(raw: row.raw, hypothesis: result.text, target: target, glossary: glossaryWords)
            perProfile[profileID] = entry
            let before = PolishText.words(input)
            wordsChanged += PolishMetrics.editOps(PolishText.words(result.text), before).distance
            inputWordCount += before.count

            if row.must != nil || row.must_not != nil {
                let problems = acceptance(result.text, row)
                acceptanceRows += 1
                if problems.isEmpty { accepted += 1 }
                print("\(problems.isEmpty ? "PASS" : "FAIL") \(id)\(problems.isEmpty ? "" : ": " + problems.joined(separator: ", "))")
            }
            if flags.contains("--show") {
                print("--- \(id)  \(PolishStep.summary(result.outcome, milliseconds: milliseconds))\(rowFlags.isEmpty ? "" : "  flags: \(rowFlags.joined(separator: ","))")"
                      + String(format: "  (prefill %.0f ms, generation %.0f ms, %d tokens, drafts %d of %d)",
                               rowPrefill, rowGenerate, rowTokens, rowAccepted, rowDrafted))
                print("in:     \(input)\nreply:  \(reply)\nfinal:  \(result.text)\ntarget: \(target)")
            }
            if let output {
                let record: [String: Any] = [
                    "id": id, "input": input, "reply": reply, "final": result.text, "target": target,
                    "outcome": PolishStep.summary(result.outcome, milliseconds: milliseconds), "ms": milliseconds,
                    "flags": rowFlags, "past": context.ownWriting.count,
                    "prefillMs": rowPrefill, "generateMs": rowGenerate, "replyTokens": rowTokens,
                    "drafted": rowDrafted, "accepted": rowAccepted,
                ]
                output.write(try! JSONSerialization.data(withJSONObject: record) + Data("\n".utf8))
            }
            if !flags.contains("--show"), (index + 1) % 25 == 0 {
                FileHandle.standardError.write(Data("\(index + 1)/\(rows.count)\n".utf8))
            }
        }
        if acceptanceRows > 0 { print("acceptance: \(accepted) of \(acceptanceRows) passed") }
        if deadlineScale != nil {
            print(String(format: "deadline: %d late, %d partly polished; gave up with a median of %.0f ms left (max %.0f ms)",
                         late, partly, percentile(gaveUpEarlyMs, 0.5), gaveUpEarlyMs.max() ?? 0))
        }
        print(raw.line("raw"))
        print(rules.line("rules"))
        print(unchecked.line("model reply"))
        print(final.line("polish (typed)"))
        for (id, entry) in perProfile.sorted(by: { $0.key < $1.key }) {
            print("-- profile \(id) (\(entry.final.rows) rows)")
            print(entry.rules.line("   rules"))
            print(entry.final.line("   polish (typed)"))
        }
        print(String(format: "words changed against the rule-cleaned text: %.1f%%; rows with screen context %d, with past writing %d",
                     100 * Double(wordsChanged) / Double(max(1, inputWordCount)), rowsWithScreen, rowsWithPast))
        let fellBack = rejections.filter { !$0.key.hasPrefix("skipped") && !$0.key.hasPrefix("apple") }.values.reduce(0, +)
        print("fell back \(fellBack) of \(rows.count): \(rejections.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
        for bucket in ["s", "m", "l"] {
            guard let values = latencies[bucket], !values.isEmpty else { continue }
            let label = ["s": "<=20 words", "m": "21-80 words", "l": ">80 words"][bucket]!
            print(String(format: "latency %@: n %d, median %.0f ms, p90 %.0f ms, max %.0f ms",
                         label, values.count, percentile(values, 0.5), percentile(values, 0.9), values.max() ?? 0))
            if let rows = splits[bucket], rows.contains(where: { $0.prefill + $0.generate > 0 }) {
                let tokens = rows.map(\.tokens).reduce(0, +), generate = rows.map(\.generate).reduce(0, +)
                let drafted = rows.map(\.drafted).reduce(0, +), accepted = rows.map(\.accepted).reduce(0, +)
                print(String(format: "  split: prefill median %.0f ms (p90 %.0f), generation median %.0f ms (p90 %.0f), other median %.0f ms; %.1f reply tokens/s, drafts accepted %d of %d (%.0f%%)",
                             percentile(rows.map(\.prefill), 0.5), percentile(rows.map(\.prefill), 0.9),
                             percentile(rows.map(\.generate), 0.5), percentile(rows.map(\.generate), 0.9),
                             percentile(rows.map(\.other), 0.5), Double(tokens) / max(0.001, generate / 1000),
                             accepted, drafted, 100 * Double(accepted) / Double(max(1, drafted))))
            }
        }
        if !contextMs.isEmpty {
            print(String(format: "past-writing pick (history vectors cached): median %.1f ms, p90 %.1f ms, max %.1f ms",
                         percentile(contextMs, 0.5), percentile(contextMs, 0.9), contextMs.max() ?? 0))
        }
        print(String(format: "prompt tokens %d (%.0f a request) after %d already processed, drafts accepted %d of %d (%.0f%%), from the transcript %d of %d, reply tokens %d in %d passes (%.2f a pass), prefill %.0f ms, generation %.0f ms (%.1f tokens/s), peak footprint %.0f MB",
                     stats.promptTokens, Double(stats.promptTokens) / Double(max(1, rows.count)), stats.reusedTokens,
                     stats.acceptedDrafts, stats.drafted, 100 * Double(stats.acceptedDrafts) / Double(max(1, stats.drafted)),
                     stats.lookupAccepted, stats.lookupDrafted, stats.replyTokens, stats.steps,
                     Double(stats.replyTokens) / Double(max(1, stats.steps)), stats.prefillMs, stats.generateMs,
                     Double(stats.replyTokens) / max(0.001, stats.generateMs / 1000), peakFootprintMB()))
        print("passes by tokens checked: " + stats.passSizes.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: " ")
              + ", draft head passes \(stats.headPasses)")
    }

    static let embedder: (any SentenceEmbedder)? = NLSentenceEmbedder()

    /// Gemma's turn markup as ChatML, for comparing a model that uses it (Qwen),
    /// with its thinking switched off.
    static func template(_ segments: [PolishPrompt.Segment], chatML: Bool) -> [PolishPrompt.Segment] {
        guard chatML else { return segments }
        return segments.map { segment in
            guard segment.trusted else { return segment }
            let text = segment.text
                .replacingOccurrences(of: "<|turn>system\n", with: "<|im_start|>system\n")
                .replacingOccurrences(of: "<|turn>user\n", with: "<|im_start|>user\n")
                .replacingOccurrences(of: "<|turn>model\n", with: "<|im_start|>assistant\n<think>\n\n</think>\n\n")
                .replacingOccurrences(of: "<turn|>", with: "<|im_end|>")
            return PolishPrompt.Segment(text: text, trusted: true)
        }
    }

    enum AppleReply {
        case success(String)
        case failure(String)
    }

    /// Apple's on-device model (FoundationModels), given the same brief,
    /// examples and context as text. A new session per request.
    final class AppleModel: @unchecked Sendable {
        let instructions: String

        init?(glossary: [String]) {
            guard case .available = SystemLanguageModel.default.availability else { return nil }
            var text = PolishPrompt.instructions(glossary: glossary) + "\n\nExamples:"
            for example in PolishPrompt.examples {
                text += "\n\n" + AppleModel.userText(example.heard, context: example.context) + "\nYou write:\n" + example.written
            }
            instructions = text
        }

        static func userText(_ text: String, context: PolishPrompt.Context) -> String {
            let block = PolishPrompt.contextBlock(context).map { "<context>\n\($0)\n</context>\n" } ?? ""
            return block + "<transcript>\n" + text + "\n</transcript>"
        }

        func reply(to text: String, context: PolishPrompt.Context) -> AppleReply {
            let semaphore = DispatchSemaphore(value: 0)
            let box = Box()
            let prompt = AppleModel.userText(text, context: context)
            let instructions = self.instructions
            Task.detached {
                do {
                    let session = LanguageModelSession(instructions: instructions)
                    let response = try await session.respond(to: prompt, options: GenerationOptions(sampling: .greedy))
                    box.set(.success(response.content))
                } catch let error as LanguageModelSession.GenerationError {
                    switch error {
                    case .guardrailViolation: box.set(.failure("guardrail"))
                    case .refusal: box.set(.failure("refusal"))
                    case .exceededContextWindowSize: box.set(.failure("context window"))
                    default: box.set(.failure("error"))
                    }
                } catch {
                    box.set(.failure("error"))
                }
                semaphore.signal()
            }
            semaphore.wait()
            return box.get()
        }

        private final class Box: @unchecked Sendable {
            private let lock = NSLock()
            private var value: AppleReply = .failure("none")
            func set(_ value: AppleReply) { lock.withLock { self.value = value } }
            func get() -> AppleReply { lock.withLock { value } }
        }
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
        fail("usage: PolishEval (--model <gguf> [--draft <gguf>] | --apple | --rescore <out.jsonl>) --input <jsonl> [--glossary <file>] [--out <jsonl>] [--limit N] [--chunk N] [--draft-max N] [--context-length N] [--template chatml] [--no-draft] [--no-lookup] [--lookup-count N] [--lookup-ngram A-B] [--no-lead] [--deadline F [--large]] [--no-screen] [--no-past] [--show]")
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }
}
