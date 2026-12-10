import Darwin
import Foundation
import FoundationModels

/// Runs Jott's real Polish code (rules, the context, the in-process model and
/// the guard) over a JSONL file and prints the
/// study's scores for the raw text, the rule-cleaned text, the model's
/// reply and what Jott would type. `make polish-eval`.
///
///   PolishEval --model <gguf> [--draft <gguf>] --input <jsonl> [--glossary <file>]
///              [--out <jsonl>] [--limit N] [--chunk N] [--draft-max N] [--context-length N]
///              [--no-screen] [--no-past] [--no-terms] [--no-lookup] [--lookup-count N] [--lookup-ngram A-B]
///              [--no-lead] [--deadline F [--large]] [--template chatml] [--style <style.json>]
///              [--rules-input] [--show]
///   PolishEval --apple --input <jsonl> ...    (Apple's on-device model, for comparison)
///   PolishEval --rescore <out.jsonl> --input <jsonl>   (the guard again over saved replies)
///
/// Each line: {"raw", "target", "app" (a bundle identifier), "screen":
/// {"app", "title", "names", "conversation", "draft", "selection"}, "past":
/// [earlier texts typed into the same app, newest first]}. Every field but
/// "raw" may be missing. The context is built as the app builds it: the
/// profile's setting, the names and terms in the past texts
/// (`PastWriting.terms`), the screen hint, for a request for a message the
/// past texts most like it (`PastWriting`, with the on-device sentence
/// embedding), and the note about a spoken list, with its second try and
/// the list written by code (`PolishLists`).
/// After Polish the row goes through `StyleStep` as in the app: the Style
/// for the kind of app ("writing": "formal", "casual" or "veryCasual";
/// Formal by default) and, for personal messages with a texting style, its
/// switches. A row's texting style is "style": a path to a style file (the
/// app's `style.json`, or a bare profile), relative to the input file;
/// `--style` gives every personal-messages row without one the same file.
/// With a style, Polish sees its register line, and for a request for a
/// message its examples instead of "past".
/// The model is given Whisper's text with the spoken emoji applied, as in
/// the app; `--rules-input` gives it the rules' text instead (the rules'
/// text is what a refusal types either way).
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

    /// One message of a conversation: "who" is "me" for the
    /// user, "Them" for the other person, or a name.
    struct Message: Decodable {
        let who: String
        let text: String
    }

    struct Row: Decodable {
        let id: String?
        /// What was said. A reply row may give it as "instruction" ("respond").
        let raw: String
        let target: String?
        let app: String?
        let screen: Screen?
        /// A reply row: the conversation before the user's reply, as Jott reads
        /// it in Messages (who said what, `MessagesTranscript`).
        let history: [Message]?
        let past: [String]?
        /// The Style the user chose for this kind of app (`DictationStyle`); Formal when missing.
        let writing: String?
        /// A texting style file, relative to the input file.
        let style: String?
        /// For acceptance rows (the site's demos and traps): text the result must
        /// contain (exactly), and words or phrases it must not (any case, whole words).
        let must: [String]?
        let must_not: [String]?
        /// Text the result must contain, any case.
        let must_ci: [String]?
        /// Characters or text the result must not contain at all, exactly (",", "\u{2014}").
        let never: [String]?
        /// The result must start with a capital letter.
        let capital: Bool?
        /// The kind of case, for the per-category counts (the cases suite).
        let category: String?

        var isAcceptance: Bool { must != nil || must_not != nil || must_ci != nil || never != nil || capital != nil }
        /// Asked for a message ("respond"): a row with a conversation, or the reply set's.
        var isRequest: Bool { request ?? (history != nil) }
        let request: Bool?

        enum CodingKeys: String, CodingKey {
            case id, raw, instruction, target, reply, app, screen, history, past, writing, style
            case must, must_not, must_ci, never, capital, request, category
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try (try? c.decodeIfPresent(String.self, forKey: .id)) ?? c.decodeIfPresent(Int.self, forKey: .id).map(String.init)
            guard let said = try c.decodeIfPresent(String.self, forKey: .raw) ?? c.decodeIfPresent(String.self, forKey: .instruction)
            else { throw DecodingError.keyNotFound(CodingKeys.raw, .init(codingPath: [], debugDescription: "raw")) }
            raw = said
            target = try c.decodeIfPresent(String.self, forKey: .target) ?? c.decodeIfPresent(String.self, forKey: .reply)
            history = try c.decodeIfPresent([Message].self, forKey: .history)
            app = try c.decodeIfPresent(String.self, forKey: .app) ?? (history != nil ? "com.apple.MobileSMS" : nil)
            screen = try c.decodeIfPresent(Screen.self, forKey: .screen)
            past = try c.decodeIfPresent([String].self, forKey: .past)
            writing = try c.decodeIfPresent(String.self, forKey: .writing)
            style = try c.decodeIfPresent(String.self, forKey: .style)
            must = try c.decodeIfPresent([String].self, forKey: .must)
            must_not = try c.decodeIfPresent([String].self, forKey: .must_not)
            must_ci = try c.decodeIfPresent([String].self, forKey: .must_ci)
            never = try c.decodeIfPresent([String].self, forKey: .never)
            capital = try c.decodeIfPresent(Bool.self, forKey: .capital)
            request = try c.decodeIfPresent(Bool.self, forKey: .request)
            category = try c.decodeIfPresent(String.self, forKey: .category)
        }

        /// The conversation as Jott's reader gives it for Messages.
        var conversation: [ConversationLine] {
            (history ?? []).map { message in
                let who = message.who.trimmingCharacters(in: .whitespaces)
                let speaker: ConversationLine.Speaker = ["me", "you"].contains(who.lowercased()) ? .me
                    : .them(who.lowercased() == "them" ? nil : who)
                return ConversationLine(speaker: speaker, text: message.text)
            }
        }
    }

    /// The acceptance check of one row: what is missing and what is there that must not be.
    static func acceptance(_ text: String, _ row: Row) -> [String] {
        var problems = (row.must ?? []).filter { !text.contains($0) }.map { "missing \"\($0)\"" }
        problems += (row.must_ci ?? []).filter { text.range(of: $0, options: .caseInsensitive) == nil }.map { "missing \"\($0)\"" }
        problems += (row.never ?? []).filter { text.contains($0) }.map { "has \"\($0)\"" }
        if row.capital == true, text.first?.isUppercase != true { problems.append("no capital first letter") }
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
            if ["--show", "--no-draft", "--no-screen", "--no-past", "--no-terms", "--apple", "--rules-input", "--no-lookup", "--no-lead",
                "--large"].contains(argument) {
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

        let inputFolder = URL(fileURLWithPath: inputPath).deletingLastPathComponent()
        var profiles: [String: PersonalStyleProfile] = [:]
        func profile(_ path: String?, relative: Bool) -> PersonalStyleProfile? {
            guard let path else { return nil }
            let url = relative && !path.hasPrefix("/") ? inputFolder.appendingPathComponent(path) : URL(fileURLWithPath: path)
            if let known = profiles[url.path] { return known }
            guard let loaded = loadProfile(url) else { fail("cannot read the texting style \(url.path)") }
            profiles[url.path] = loaded
            return loaded
        }
        let defaultStyle = profile(options["--style"], relative: false)
        let pastLibrary = PastWritingLibrary(embedder: { embedder })
        var formatting = PolishMetrics.Formatting(), texting = PolishMetrics.Texting()
        var replyStats = PolishMetrics.Replies()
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
        var listRows = 0, listsAsked = 0, listsRetried = 0, listsByCode = 0
        var accepted = 0, acceptanceRows = 0
        var byCategory: [String: (passed: Int, rows: Int)] = [:]
        var falseCompose: [String] = []
        let glossaryWords = Set(glossary.flatMap(PolishText.words))
        for (index, row) in rows.enumerated() {
            let id = row.id ?? String(index)
            let target = row.target ?? ""
            let trimmed = row.raw.trimmingCharacters(in: .whitespacesAndNewlines)
            // What a refusal types: the rules' text, as in the app.
            let ruled = SpokenEmoji.apply(RuleCleanup.clean(trimmed))
            // The model reads Whisper's text, as in the app (`PolishStep.modelInput`);
            // --rules-input gives it the rules' text instead, for comparison.
            let input = flags.contains("--rules-input") || ruled.isEmpty ? ruled : PolishStep.modelInput(whisper: trimmed)
            let kind = AppKindTable.kind(forBundleIdentifier: row.app)
            let style = PersonalStyleHints.messagingKinds.contains(kind)
                ? (profile(row.style, relative: true) ?? defaultStyle) : nil
            // As the app: messages the user sent before only for what may be a request for one.
            let composing = PolishStep.mayCompose(in: kind, input)
            let hint = PersonalStyleHints.hint(for: kind, dictation: composing ? input : "", profile: style, embedder: embedder)
            let profileID = PolishProfiles.id(forBundleIdentifier: row.app)
            let profile = PolishProfiles.profile(forBundleIdentifier: row.app)

            // The context, as the app builds it (picking the past texts is
            // timed: in the app the history's vectors are made while the
            // user speaks, so a dictation pays for its own text only).
            var context = PolishPrompt.Context(appName: row.screen?.app ?? (row.history != nil ? "Messages" : ""),
                                               setting: profile.setting)
            if !flags.contains("--no-screen"), row.history != nil {
                // As the app reads Messages: who said what, through the same hint.
                let read = ScreenContext(appName: "Messages", windowTitle: row.screen?.title,
                                         visibleText: row.conversation.map(\.text), conversation: row.conversation)
                let names = ScreenContextTerms.terms(in: read, excluding: glossary)
                context.screen = ScreenContextPrompt.hint(from: read, names: names)
                if context.screen != nil { rowsWithScreen += 1 }
            } else if !flags.contains("--no-screen"), let screen = row.screen {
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
            context.register = hint?.register ?? ""
            let past = flags.contains("--no-past") ? [] : Array((row.past ?? []).prefix(PastWriting.maxCandidates))
            if !flags.contains("--no-terms") { context.terms = PastWriting.terms(in: past, excluding: glossary) }
            if composing, let hint {
                context.reference = hint.examples
            } else if composing, !past.isEmpty {
                let candidates = past.enumerated()
                    .map { PastWriting.Candidate(id: "\(id)-\($0.offset)-\($0.element.count)", text: $0.element) }
                pastLibrary.warm(Array(candidates))
                let queryStart = DispatchTime.now()
                context.reference = pastLibrary.examples(for: input, from: Array(candidates))
                contextMs.append(DictationTimings.milliseconds(since: queryStart))
            }
            if !context.reference.isEmpty || !context.terms.isEmpty { rowsWithPast += 1 }
            let list = PolishLists.forTranscript(input)
            if list != nil { listRows += 1 }

            // As in the app, the start of the request (the context but what
            // is picked for the dictation) is processed while the user
            // speaks, before Polish's time starts.
            if let llama, !flags.contains("--no-lead"), !input.isEmpty {
                var known = context
                known.reference = []
                do { try llama.prepare(template(PolishPrompt.lead(known), chatML: chatML)) } catch { fail("prepare failed: \(error)") }
            }
            let started = DispatchTime.now()
            let statsBefore = stats
            var replies: [String] = []
            var failed = false
            var composingLate = false
            var rawReplies: [String] = []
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
                let words = PolishText.words(input).count
                let seconds = deadlineScale.map { $0 * PolishStep.deadline(words: words, large: flags.contains("--large")) }
                let deadline = seconds.map { started + $0 }
                // As the app: a short dictation may be a request for a message, with its own budget.
                let composeSeconds = composing && pieces.count == 1
                    ? deadlineScale.flatMap { scale in PolishStep.composeDeadline(words: words, large: flags.contains("--large")).map { $0 * scale } }
                    : nil
                context.format = list.map { PolishLists.note($0) } ?? ""
                for piece in pieces {
                    do {
                        let reply = try llama.reply(
                            to: template(PolishPrompt.request(piece, context: context), chatML: chatML),
                            maxTokens: PolishPrompt.maxReplyTokens(for: piece), deadline: deadline,
                            composeDeadline: composeSeconds.map { started + $0 }, onComposing: { composingLate = true },
                            stats: &stats)
                        guard let reply else {
                            let left = Double(deadline!.uptimeNanoseconds) / 1e6 - Double(DispatchTime.now().uptimeNanoseconds) / 1e6
                            gaveUpEarlyMs.append(max(0, left))
                            break
                        }
                        composingLate = false
                        rawReplies.append(reply)
                        replies.append(PolishPrompt.cleanedReply(reply))
                    } catch {
                        failed = true
                    }
                }
                if replies.isEmpty, deadline != nil, !failed { late += 1 }
                else if replies.count < pieces.count, !failed { partly += 1; replies += pieces.dropFirst(replies.count) }
                // As the app: a reply without the spoken list is asked for once more.
                if let list, replies.count == 1, let first = rawReplies.first, PolishLists.needsAnotherTry(list, reply: first),
                   deadline.map({ DispatchTime.now() < $0 }) ?? true {
                    listsRetried += 1
                    var again = context
                    again.format = PolishLists.note(list, again: true)
                    if let second = try? llama.reply(to: template(PolishPrompt.request(input, context: again), chatML: chatML),
                                                     maxTokens: PolishPrompt.maxReplyTokens(for: input), deadline: deadline,
                                                     composeDeadline: nil, onComposing: {}, stats: &stats),
                       !PolishLists.needsAnotherTry(list, reply: second) {
                        rawReplies = [second]
                        replies = [PolishPrompt.cleanedReply(second)]
                    }
                }
            }
            let reply = rescoring ? replies[0] : PolishPrompt.joinReplies(pieces: pieces, replies: replies)
            let composes = PolishStep.composes(in: kind)
            let ruledOutput = ReplacementRules.Output(text: ruled, protected: [])
            let polished = input.isEmpty || failed
                ? PolishStep.Result(text: ruled, outcome: .skipped(failed ? .failed : .nothing), protected: [])
                : replies.isEmpty && !rescoring
                ? PolishStep.withoutReply(.late, ruled: ruledOutput, composing: composingLate, composes: composes)
                : PolishStep.finish(input: input, reply: reply, protectedTexts: [], inputProtected: [],
                                    keepsCode: profile.showsCode, dictionary: glossary, chat: PolishStep.isChat(kind),
                                    composes: composes, fallback: ruledOutput, list: list)
            if let list, PolishPrompt.composedMessage(reply) == nil, polished.outcome == .polished {
                listsAsked += 1
                if !PolishLists.isWritten(list, in: PolishPrompt.cleanedReply(reply)) { listsByCode += 1 }
            }
            // A refusal types the rules' text, whatever the model was given; a
            // message that could not be written types nothing.
            let typed: String
            switch polished.outcome {
            case .polished, .composed, .notComposed: typed = polished.text
            default: typed = ruled
            }
            let styled = StyleStep.apply(ReplacementRules.Output(text: typed, protected: []), kind: kind,
                                         chosen: row.writing.flatMap(DictationStyle.init(rawValue:)) ?? .formal,
                                         hint: hint, dictionary: glossary, composed: polished.outcome == .composed)
            let result = PolishStep.Result(text: styled.text, outcome: polished.outcome, protected: [])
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
            replyStats.add(outcome: result.outcome, typed: result.text, target: target, isRequest: row.isRequest,
                           milliseconds: milliseconds)

            _ = raw.add(raw: row.raw, hypothesis: row.raw, target: target, glossary: glossaryWords)
            _ = rules.add(raw: row.raw, hypothesis: input, target: target, glossary: glossaryWords)
            _ = unchecked.add(raw: row.raw, hypothesis: reply.isEmpty ? input : reply, target: target, glossary: glossaryWords)
            let rowFlags = final.add(raw: row.raw, hypothesis: result.text, target: target, glossary: glossaryWords)
            var entry = perProfile[profileID] ?? (PolishMetrics.Summary(), PolishMetrics.Summary())
            _ = entry.rules.add(raw: row.raw, hypothesis: input, target: target, glossary: glossaryWords)
            _ = entry.final.add(raw: row.raw, hypothesis: result.text, target: target, glossary: glossaryWords)
            perProfile[profileID] = entry
            formatting.add(hypothesis: result.text, target: target)
            if PersonalStyleHints.messagingKinds.contains(kind) { texting.add(result.text) }
            let before = PolishText.words(input)
            wordsChanged += PolishMetrics.editOps(PolishText.words(result.text), before).distance
            inputWordCount += before.count

            // The worst failure: a dictation typed as a message Polish wrote (or as nothing).
            if !row.isRequest {
                switch result.outcome {
                case .composed, .notComposed: falseCompose.append(id)
                default: break
                }
            }
            if row.isAcceptance {
                let problems = acceptance(result.text, row)
                acceptanceRows += 1
                if problems.isEmpty { accepted += 1 }
                if let category = row.category {
                    var entry = byCategory[category] ?? (0, 0)
                    entry.rows += 1
                    if problems.isEmpty { entry.passed += 1 }
                    byCategory[category] = entry
                }
                print("\(problems.isEmpty ? "PASS" : "FAIL") \(id)\(problems.isEmpty ? "" : ": " + problems.joined(separator: ", "))")
            }
            if flags.contains("--show") {
                print("--- \(id)  \(PolishStep.summary(result.outcome, milliseconds: milliseconds))\(rowFlags.isEmpty ? "" : "  flags: \(rowFlags.joined(separator: ","))")"
                      + String(format: "  (prefill %.0f ms, generation %.0f ms, %d tokens, drafts %d of %d)",
                               rowPrefill, rowGenerate, rowTokens, rowAccepted, rowDrafted))
                print("in:     \(input)\nreply:  \(reply)\nfinal:  \(result.text)\ntarget: \(target)")
                let raw = rawReplies.joined(separator: " ")
                if !rawReplies.isEmpty, raw != reply { print("raw:    \(raw.debugDescription)") }
                if hint != nil { print("style:  \(styled.note); reference: \(context.reference.joined(separator: " | "))") }
                if !context.terms.isEmpty { print("terms:  \(context.terms.joined(separator: ", "))") }
            }
            if let output {
                let record: [String: Any] = [
                    "id": id, "input": input, "reply": reply, "final": result.text, "target": target,
                    "outcome": PolishStep.summary(result.outcome, milliseconds: milliseconds), "ms": milliseconds,
                    "flags": rowFlags, "past": context.reference.count, "terms": context.terms.count,
                    "list": list?.count ?? 0, "category": row.category ?? "",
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
        for (category, entry) in byCategory.sorted(by: { $0.key < $1.key }) {
            print("category \(category): \(entry.passed) of \(entry.rows)")
        }
        print("false compose (a dictation typed as a written message, or as nothing): \(falseCompose.count)"
              + (falseCompose.isEmpty ? "" : " (\(falseCompose.joined(separator: ", ")))"))
        if listRows > 0 {
            print("spoken lists: \(listRows) rows; asked again \(listsRetried); written by code \(listsByCode) of \(listsAsked) polished")
        }
        if deadlineScale != nil {
            print(String(format: "deadline: %d late, %d partly polished; gave up with a median of %.0f ms left (max %.0f ms)",
                         late, partly, percentile(gaveUpEarlyMs, 0.5), gaveUpEarlyMs.max() ?? 0))
        }
        print(raw.line("raw"))
        print(rules.line("rules"))
        print(unchecked.line("model reply"))
        print(final.line("polish (typed)"))
        print(formatting.line("formatting (typed)"))
        if texting.rows > 0 { print(texting.line("personal messages (typed)")) }
        for line in replyStats.lines() { print(line) }
        for (id, entry) in perProfile.sorted(by: { $0.key < $1.key }) {
            print("-- profile \(id) (\(entry.final.rows) rows)")
            print(entry.rules.line("   rules"))
            print(entry.final.line("   polish (typed)"))
        }
        print(String(format: "words changed against the rule-cleaned text: %.1f%%; rows with screen context %d, with past writing (terms or reference) %d",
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

    /// The app's `style.json` ({"version", "profile"}) or a bare profile.
    static func loadProfile(_ url: URL) -> PersonalStyleProfile? {
        struct Stored: Decodable { let profile: PersonalStyleProfile }
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(Stored.self, from: data))?.profile ?? (try? decoder.decode(PersonalStyleProfile.self, from: data))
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
        fail("usage: PolishEval (--model <gguf> [--draft <gguf>] | --apple | --rescore <out.jsonl>) --input <jsonl> [--glossary <file>] [--out <jsonl>] [--limit N] [--chunk N] [--draft-max N] [--context-length N] [--template chatml] [--style <style.json>] [--rules-input] [--no-draft] [--no-lookup] [--lookup-count N] [--lookup-ngram A-B] [--no-lead] [--deadline F [--large]] [--no-screen] [--no-past] [--no-terms] [--show]")
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }
}
