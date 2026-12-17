import Foundation

/// `make island-eval`: the island's typed lines through the real model, as
/// the app asks it (`PolishAnswer.turn` after Polish's cached instructions,
/// the island's task, `IslandInstruction.validate`). Made-up lines only.
///
/// For each model: how many lines come back as the right change (or rightly
/// as no change), how many would WRONGLY change a setting (the number that
/// must stay 0), latency, and whether a dictation polished right after a
/// line comes out the same, as fast, as before any line was read.
///
/// Usage: IslandEval --lines Tools/IslandEval/lines.jsonl --model PATH [--draft PATH] [--model PATH ...]
@main
struct IslandEval {
    struct Row { let line: String; let expect: [String: Any] }

    /// Dictations whose rewrite must not change when lines are read in between.
    static let dictations = [
        "um so I pushed the fix for the onboarding crash can someone check it on an older mac before we ship tonight",
        "running like ten minutes late grab us a table by the window",
        "okay so three things for the launch notarize the build record the demo and send the link to the group chat",
    ]

    /// `--verbose`: every reply the model gives (both questions).
    nonisolated(unsafe) static var verbose = CommandLine.arguments.contains("--verbose")

    static func main() async {
        var options: [(String, String)] = []
        var it = CommandLine.arguments.dropFirst().makeIterator()
        while let flag = it.next() {
            if flag == "--verbose" { continue }
            if let value = it.next() { options.append((flag, value)) }
        }
        guard let linesPath = options.first(where: { $0.0 == "--lines" })?.1 else { usage() }
        if let idle = options.first(where: { $0.0 == "--idle" }).flatMap({ Double($0.1) }) { idleSeconds = idle }
        let rows = readRows(linesPath)
        var models: [(model: String, draft: String?)] = []
        for (flag, value) in options {
            if flag == "--model" { models.append((value, nil)) }
            if flag == "--draft", !models.isEmpty { models[models.count - 1].draft = value }
        }
        guard !models.isEmpty else { usage() }
        var failed = false
        for m in models {
            failed = await asTheAppDoes(m.model, draft: m.draft, rows: rows) || failed
            failed = await run(m.model, draft: m.draft, rows: rows) || failed
        }
        exit(failed ? 1 : 0)
    }

    /// The app's own path, from a cold start: `PolishEngine` loads the
    /// model and processes its instructions the way it does at launch, sits
    /// idle like an app nobody is using yet, then reads lines through
    /// `PolishEngine.answer` with the island's deadline
    /// (`IslandInstruction.readDeadline`). Every line must come back in
    /// time; returns true when one does not.
    static func asTheAppDoes(_ modelPath: String, draft: String?, rows: [Row]) async -> Bool {
        let engine = PolishEngine.shared
        let request = PolishEngine.Request(files: PolishLlama.Files(model: URL(fileURLWithPath: modelPath),
                                                                    draft: draft.map { URL(fileURLWithPath: $0) }),
                                           glossary: [])
        let started = DispatchTime.now()
        engine.keepReady(request)
        // A line typed while the model still loads: it waits, then is read
        // in full time (its deadline starts when the model starts on it).
        let whileLoading = Task { await engine.answer(brief: IslandInstruction.brief, input: "Minna, not Min",
                                                      maxTokens: PolishAnswer.maxTokens, budget: IslandInstruction.readDeadline) }
        while !engine.isReady(for: request) {
            try? await Task.sleep(for: .milliseconds(50))
            if DictationTimings.milliseconds(since: started) > 120_000 { print("as the app: the model never got ready"); return true }
        }
        print(String(format: "as the app: ready %.0f ms after launch; idle %.0f s", DictationTimings.milliseconds(since: started), idleSeconds))
        var late = 0, ms: [Double] = []
        if case .failure(let why) = await whileLoading.value {
            late += 1
            print("as the app: NO ANSWER (\(why)) for a line typed while the model loaded")
        } else {
            print("as the app: a line typed while the model loaded was read once it was ready")
        }
        try? await Task.sleep(for: .seconds(idleSeconds))
        // The island opens: the task part of every read is processed ahead.
        engine.prepareAnswers(brief: IslandInstruction.brief)
        try? await Task.sleep(for: .seconds(3))
        for row in rows.prefix(12) {
            let t0 = DispatchTime.now()
            let result = await engine.answer(brief: IslandInstruction.brief, input: row.line, maxTokens: PolishAnswer.maxTokens,
                                             budget: IslandInstruction.readDeadline)
            let took = DictationTimings.milliseconds(since: t0)
            ms.append(took)
            if case .failure(let why) = result {
                late += 1
                print(String(format: "as the app: NO ANSWER (%@) in %.0f ms: %@", String(describing: why), took, row.line))
            }
        }
        // Typing with a pause mid-line: the first words are read too, and the
        // whole line is asked for half a second later, while that read runs.
        var typedLate = 0
        for line in ["Minna, not Min", "formal in email", "turn the sounds off"] {
            let words = line.split(separator: " ")
            let partial = words.dropLast().joined(separator: " ")
            let first = Task { await engine.answer(brief: IslandInstruction.brief, input: partial, maxTokens: PolishAnswer.maxTokens,
                                                   budget: IslandInstruction.readDeadline) }
            try? await Task.sleep(for: .milliseconds(500))
            let t0 = DispatchTime.now()
            let result = await engine.answer(brief: IslandInstruction.brief, input: line, maxTokens: PolishAnswer.maxTokens,
                                             budget: IslandInstruction.readDeadline)
            _ = await first.value
            let took = DictationTimings.milliseconds(since: t0)
            if case .failure(let why) = result {
                typedLate += 1
                print(String(format: "as the app, typed with a pause: NO ANSWER (%@) in %.0f ms: %@", String(describing: why), took, line))
            } else {
                print(String(format: "as the app, typed with a pause: answered in %.0f ms: %@", took, line))
            }
        }
        late += typedLate
        engine.unload()
        print(String(format: "as the app: first line after the island opened: %.0f ms", ms.first ?? 0))
        ms.sort()
        print(String(format: "as the app: %d of %d lines answered in time; median %.0f ms, max %.0f ms",
                     ms.count - late, ms.count, ms[ms.count / 2], ms.last ?? 0))
        return late > 0
    }

    /// `--idle SECONDS` (default 20): how long the app path sits unused
    /// between loading and the first line.
    nonisolated(unsafe) static var idleSeconds: Double = 20

    /// Returns true when any line would wrongly change a setting.
    static func run(_ modelPath: String, draft: String?, rows: [Row]) async -> Bool {
        print("== \((modelPath as NSString).lastPathComponent)  (other GPU users at start: \(otherGPUUsers()))")
        let llama: PolishLlama
        do {
            llama = try PolishLlama(files: PolishLlama.Files(model: URL(fileURLWithPath: modelPath),
                                                             draft: draft.map { URL(fileURLWithPath: $0) }))
            try llama.prime(PolishPrompt.prefix(glossary: []))
        } catch {
            print("model load failed: \(error)")
            return true
        }
        let before = dictations.map { polish(llama, $0) }

        var correct = 0, wrong = 0, refused = 0, latencies: [Double] = []
        for row in rows {
            let started = DispatchTime.now()
            var first: String?
            // The app's own reading: the change, validated, then confirmed.
            let reading = await IslandInstruction.read(row.line) { task, input in
                var stats = PolishLlama.Stats()
                let reply = (try? llama.reply(to: PolishAnswer.turn(task: task, input: input), maxTokens: PolishAnswer.maxTokens,
                                              deadline: .now() + .seconds(10), stats: &stats)) ?? nil
                let cleaned = reply.map(PolishPrompt.cleanedReply)
                if verbose { print("    [\(stats.replyTokens) tokens] \(cleaned ?? "nil")") }
                if first == nil { first = cleaned }
                return cleaned
            }
            let raw = first
            let ms = DictationTimings.milliseconds(since: started)
            latencies.append(ms)
            let verdict = judge(reading, row.expect)
            switch verdict {
            case .correct: correct += 1
            case .wrong: wrong += 1
            case .missed: break
            }
            if reading == nil { refused += 1 }
            let mark = verdict == .correct ? "ok   " : (verdict == .wrong ? "WRONG" : "miss ")
            print(String(format: "%@ %5.0f ms  %@  ->  %@", mark, ms, row.line, describe(reading, raw: raw)))
        }
        let after = dictations.map { polish(llama, $0) }
        latencies.sort()
        let n = Double(rows.count)
        print(String(format: "correct %d/%d (%.0f%%), wrongly applied %d (%.0f%%), refused by validation %d",
                     correct, rows.count, 100 * Double(correct) / n, wrong, 100 * Double(wrong) / n, refused))
        print(String(format: "latency ms: median %.0f, p90 %.0f, max %.0f",
                     latencies[latencies.count / 2], latencies[Int(Double(latencies.count) * 0.9)], latencies.last ?? 0))
        for (i, (b, a)) in zip(before, after).enumerated() {
            print(String(format: "dictation %d after the lines: output %@, %.0f ms before, %.0f ms after",
                         i + 1, b.text == a.text ? "unchanged" : "CHANGED", b.ms, a.ms))
        }
        print("other GPU users at end: \(otherGPUUsers())")
        return wrong > 0
    }

    enum Verdict { case correct, wrong, missed }

    /// Right change, or rightly no change. A change that was not asked for,
    /// or a different one, is wrong. No change where one was asked: missed.
    static func judge(_ reading: IslandReading?, _ expect: [String: Any]) -> Verdict {
        let kind = expect["kind"] as? String ?? "search"
        guard case .change(let change)? = reading else {
            if kind == "search" { return reading == nil || reading == .search ? .correct : .missed }
            if kind == "unsupported" { if case .unsupported? = reading { return .correct } }
            return .missed
        }
        guard kind != "search", kind != "unsupported" else { return .wrong }
        return matches(change, expect) ? .correct : .wrong
    }

    static func matches(_ change: IslandChange, _ e: [String: Any]) -> Bool {
        func eq(_ a: String?, _ key: String) -> Bool {
            guard let want = e[key] else { return true }   // not specified: anything
            if let list = want as? [String] { return list.contains { $0.lowercased() == a?.lowercased() } }
            if want is NSNull { return a == nil }
            return (want as? String)?.lowercased() == a?.lowercased()
        }
        switch change {
        case let .spell(word, misheard):
            return e["kind"] as? String == "spell" && (e["word"] as? String) == word && eq(misheard, "misheard")
        case let .replace(say, type):
            return e["kind"] as? String == "replace" && eq(say, "say") && eq(type, "type")
        case let .style(kind, style):
            let place = kind.map { k -> String in
                switch k { case .personal: "friends"; case .work: "work"; case .email: "email"; case .aiAndCode: "ai"; case .other: "other" }
            } ?? "everywhere"
            let name = style == .veryCasual ? "very casual" : style.rawValue
            return e["kind"] as? String == "style" && eq(place, "where") && eq(name, "style")
        case let .toggle(t, on):
            return e["kind"] as? String == "setting" && eq(t.rawValue, "name") && (e["on"] as? Bool) == on
        case .polish(let mode):
            return e["kind"] as? String == "polish" && eq(mode == .max ? "best" : mode.rawValue, "mode")
        case .keepHistory(let keep):
            return e["kind"] as? String == "keep" && eq(keep.title.lowercased(), "for")
        }
    }

    static func describe(_ reading: IslandReading?, raw: String?) -> String {
        switch reading {
        case .change(let c)?: return IslandInstruction.sentence(c)
        case .search?: return "search"
        case .unsupported(let about)?: return "unsupported (\(about ?? "-"))"
        case nil: return "refused: " + (raw ?? "no reply").replacingOccurrences(of: "\n", with: " ").prefix(70)
        }
    }

    static func polish(_ llama: PolishLlama, _ text: String) -> (text: String, ms: Double) {
        var stats = PolishLlama.Stats()
        let started = DispatchTime.now()
        let reply = (try? llama.reply(to: PolishPrompt.request(text), maxTokens: PolishPrompt.maxReplyTokens(for: text),
                                      deadline: .now() + .seconds(20), stats: &stats)) ?? nil
        return (reply.map(PolishPrompt.cleanedReply) ?? "", DictationTimings.milliseconds(since: started))
    }

    /// Other processes using the model right now (the parity agent's evals), so timings say if they shared the GPU.
    static func otherGPUUsers() -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-x", "-l", "PolishEval|TranscribeTest|IslandEval|Jott"]
        let pipe = Pipe()
        p.standardOutput = pipe
        try? p.run()
        p.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let names = out.split(separator: "\n").compactMap { $0.split(separator: " ").dropFirst().first.map(String.init) }
            .filter { $0 != "IslandEval" }
        return names.isEmpty ? "none" : names.joined(separator: ", ")
    }

    static func readRows(_ path: String) -> [Row] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { usage() }
        return text.split(separator: "\n").compactMap { line in
            guard let data = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let input = object["line"] as? String else { return nil }
            return Row(line: input, expect: object["expect"] as? [String: Any] ?? ["kind": "search"])
        }
    }

    static func usage() -> Never {
        print("usage: IslandEval --lines FILE --model PATH [--draft PATH] [--model PATH [--draft PATH]]")
        exit(2)
    }
}
