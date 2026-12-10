import Foundation

/// Measures what the Dictionary's prompt does to Whisper (`make vocabulary-bench`).
///
/// Synthesises speech with `say -o` (it writes files and plays nothing) into
/// a folder, then transcribes every clip with the app's own LocalWhisperEngine
/// and RuleCleanup under several prompts and prints:
///
/// - names: how often each Dictionary term comes out spelled exactly as
///   written, with no Dictionary, with the prompt as Jott built it before
///   0.3.1 (`legacyPrompt`), and with `WhisperSettings.initialPrompt` today;
///   each with a one-term Dictionary (just that term) and with all 19 terms;
/// - ordinary sentences: word error rate, and Dictionary spellings that
///   appear where the sentence used the common word ("cut me some slack");
/// - punctuation: marks and sentence ends per 100 words in Whisper's raw
///   text on long, fast monologues, with a Dictionary of "Jott" and of ten words;
/// - speed: median and worst Whisper time per clip.
///
/// Synthetic voices, not anyone's real speech: some names are said oddly
/// (`spoken` respells three of them), so read the per-term rows with care.
/// Usage: VocabularyBench --model <ggml> --vad <silero> --fixtures <folder> [--quick]
@main
struct VocabularyBenchMain {
    struct Clip {
        enum Kind { case name(String), control, monologue }
        let kind: Kind
        let url: URL
        let expected: String
    }

    struct Config {
        let name: String
        let prompt: (Clip) -> String?
        /// The prompt as Jott passed it before 0.3.1: tokenized by whisper.cpp.
        var legacy = false
    }

    static let terms = [
        "Jott", "Slack", "Figma", "Notion", "Linear", "Vercel", "Supabase", "Anthropic", "Kubernetes", "Postgres",
        "Tailscale", "Raycast", "Stripe", "Brindlewick", "Quellix", "Nuvora", "Anaïs", "Siobhan", "Mbappé",
    ]
    /// What `say` is given where the written form would be mispronounced.
    static let spoken = ["Anaïs": "Anna-eese", "Siobhan": "Shivawn", "Mbappé": "Em-bap-ay"]
    static let templates = [
        "start": "%@ is the one we picked for the new project.",
        "middle": "I think we should talk about %@ at the meeting tomorrow.",
        "end": "The thing I keep coming back to is %@.",
        "one": "%@.",
        "three": "Ask %@ again.",
        "using": "I'm using %@ to write this.",
        "didnt": "%@ didn't hear me.",
        "open": "Open %@.",
    ]
    static let jotOnly: Set<String> = ["using", "didnt", "open"]

    /// Ordinary sentences; several use a Dictionary term's common word or a
    /// sound-alike of "Jott" (jaw, shot, got, the verb "jot").
    static let control = [
        "I dropped my jaw when I saw the price.", "Take a shot at the first question and see how it goes.",
        "I got the tickets for the game on Saturday.", "Let me jot that down before I forget it.",
        "Can you jot down the address for me?", "He took a long shot and it paid off.",
        "My jaw still hurts from the dentist.", "We got there just in time for dinner.",
        "Cut me some slack, it has been a long week.", "There is too much slack in this rope.",
        "The growth was roughly linear over the last year.", "She took a class in linear algebra.",
        "I had a notion that something was wrong.", "He has no notion of how much this costs.",
        "The shirt has a thin red stripe on the sleeve.", "There is a white stripe down the middle of the road.",
        "The dog jumped over the fence and ran into the garden.", "Please remind me to call my mother this evening.",
        "The meeting has been moved to three o'clock on Thursday.", "I need to buy milk, eggs and bread on the way home.",
        "Could you send me the report by the end of the day?", "The weather is supposed to be nice this weekend.",
        "We should probably leave early to avoid the traffic.", "I have been reading a really good book about history.",
        "The kids are playing outside in the yard.", "Let's grab lunch together sometime next week.",
        "The train was delayed by about twenty minutes this morning.", "I think the new design looks much cleaner than the old one.",
        "Make sure you lock the door when you leave.", "She said she would be back in about an hour.",
        "The coffee shop on the corner makes great pastries.", "Our flight leaves at seven in the morning.",
        "I forgot my umbrella and got completely soaked.", "He spent the whole afternoon fixing the bike.",
        "The plants need water at least twice a week.", "Thanks for helping me move the couch yesterday.",
        "I will be working from home on Friday.", "The restaurant was full, so we went somewhere else.",
        "Can you turn the music down a little bit?", "We are planning a trip to the mountains in the spring.",
        "The printer on the second floor is out of paper again.", "My phone battery dies faster than it used to.",
        "I would like to schedule a call with the design team.", "The budget for the project is still not approved.",
        "Please review the document and leave your comments.", "The new hire starts on Monday and will need a laptop.",
        "We shipped the update last night and nothing broke.", "I am not sure the numbers in this table add up.",
        "Let's move the deadline to the end of the month.", "He asked whether we could meet a bit earlier.",
        "The soup needs a little more salt and pepper.", "I have a dentist appointment at ten tomorrow.",
        "It took me an hour to find a parking spot.", "The movie was much longer than I expected.",
        "She painted the kitchen a pale shade of green.", "Our neighbors are having a party tonight.",
        "I usually go for a run before breakfast.", "The store closes early on Sundays.",
        "We need to hire two more engineers this quarter.", "Remember to water the tomatoes while I am away.",
        "That was a great shot from halfway down the court.", "I got a little lost on the way to your house.",
        "Please write the notes in a shared document so everyone can see them.", "The jaw of the crocodile is incredibly strong.",
    ]

    static let monologues = [
        "So I tried the new version this morning and it mostly works. The startup is faster, the window opens right away, and the sync no longer hangs when the network drops. There are still a few problems though. The search box forgets what I typed when I switch tabs, which is annoying. The export button is hidden behind a menu, and nobody will find it there. Also, the dark mode colors are too low contrast, especially the gray text on the sidebar. I think we should fix the search first, then move the export button, and leave the colors for next week. Let me know if you disagree.",
        "I want to write down what happened at the meeting before I forget. We agreed to delay the launch by two weeks because the payment flow is not ready. Maria will own the testing plan, and Tom will talk to the support team about the new help articles. We also decided to cut the referral feature from this release. It was a hard call, but it keeps the scope small. The next check in is on Thursday at ten. If anything slips before then, we will move the date again instead of rushing.",
        "Honestly, I think the hardest part of this project is not the code at all. It is getting everyone to agree on what we are building. Every week someone brings a new idea, and every idea sounds reasonable on its own. But together they make the product confusing. What I would like to do is write a one page description of the core use case and pin it at the top of the channel. Then, when a new idea comes up, we can ask a simple question. Does this make the core use case better, or does it make the product bigger? If it only makes it bigger, it waits. I know that sounds strict, but I think it will save us months.",
        "Quick update on the house. The plumber came yesterday and fixed the leak under the sink, but he said the pipes in the basement are old and will need replacing within a year. He gave us a quote, and it is more than we expected. I also called the electrician about the outlet in the kitchen. He can come next Tuesday in the afternoon. The roof is fine for now. I am going to ask two other plumbers for quotes before we decide anything. Can you check whether the insurance covers any of this? I put the papers in the blue folder on the desk.",
        "Here are my notes from reading the proposal. The problem statement is clear and the data supports it. The solution section is weaker. It describes what the system will do, but not how we will know it worked. I would add two or three measurable goals, for example response time under one second, or fewer than five support tickets a week. The cost estimate looks low to me. It leaves out hosting, monitoring, and the time we will spend on maintenance after launch. Finally, the timeline assumes nobody takes vacation in August, which never happens. Overall it is a good start, and with these changes I would support it.",
        "Okay, so the trip. We fly out on Friday morning, early, around seven. Pack light, because we only have carry on bags. The hotel is near the old town, about twenty minutes from the airport by train. On Saturday I would like to walk around the market in the morning and visit the museum after lunch. Sunday is free, so we can sleep in, maybe rent bikes, and have a long dinner. We come back on Monday night. Do not forget your charger this time, and bring a jacket, since it gets cold in the evenings. I already booked the restaurant for Saturday.",
    ]

    /// The prompt text exactly as Jott built it before 0.3.1: the terms joined
    /// by ", ", no full stop ("Jott" alone for a one-word Dictionary).
    static func legacyPrompt(_ terms: [String]) -> String? {
        terms.isEmpty ? nil : terms.joined(separator: ", ")
    }

    static func main() async {
        var arguments = Array(CommandLine.arguments.dropFirst())
        var model: String?, vad: String?, folder: String?
        var quick = false
        while !arguments.isEmpty {
            let argument = arguments.removeFirst()
            switch argument {
            case "--model": model = arguments.first; arguments = Array(arguments.dropFirst())
            case "--vad": vad = arguments.first; arguments = Array(arguments.dropFirst())
            case "--fixtures": folder = arguments.first; arguments = Array(arguments.dropFirst())
            case "--quick": quick = true
            default: break
            }
        }
        guard let model, let vad, let folder else {
            FileHandle.standardError.write(Data("usage: VocabularyBench --model <ggml> --vad <silero> --fixtures <folder> [--quick]\n".utf8))
            exit(64)
        }
        let voices = quick ? ["Samantha", "Daniel"] : ["Samantha", "Daniel", "Karen", "Moira"]
        let rates: [(String, Int?)] = [("natural", nil), ("fast", 250)]
        let clips = synthesise(into: URL(fileURLWithPath: folder), voices: voices, rates: rates)

        let ten = Array(terms.prefix(10))
        func own(_ clip: Clip) -> [String] {
            if case .name(let term) = clip.kind { return [term] }
            return []
        }
        func monologueOnly(_ list: [String]) -> (Clip) -> [String] {
            { if case .monologue = $0.kind { return list }; return [] }
        }
        let after = { (list: [String]) in WhisperSettings.initialPrompt(fromVocabulary: list.joined(separator: "\n")) }
        let nameConfigs = [
            Config(name: "no Dictionary", prompt: { _ in nil }),
            Config(name: "before, own term", prompt: { legacyPrompt(own($0)) }, legacy: true),
            Config(name: "before, 19 terms", prompt: { _ in legacyPrompt(terms) }, legacy: true),
            Config(name: "after, own term", prompt: { after(own($0)) }),
            Config(name: "after, 19 terms", prompt: { _ in after(terms) }),
        ]
        let monologueConfigs = [
            Config(name: "no Dictionary", prompt: { _ in nil }),
            Config(name: "before, \"Jott\"", prompt: { legacyPrompt(monologueOnly(["Jott"])($0)) }, legacy: true),
            Config(name: "before, 10 terms", prompt: { legacyPrompt(monologueOnly(ten)($0)) }, legacy: true),
            Config(name: "after, \"Jott\"", prompt: { after(monologueOnly(["Jott"])($0)) }),
            Config(name: "after, 10 terms", prompt: { after(monologueOnly(ten)($0)) }),
        ]

        let engine = LocalWhisperEngine(paths: WhisperModelPaths(model: URL(fileURLWithPath: model), vad: URL(fileURLWithPath: vad)))
        do { try engine.loadSynchronously() } catch {
            print("model load failed: \(error.localizedDescription)")
            exit(1)
        }

        // Clip by clip, every config in turn, so a slow stretch of the
        // machine affects all configs alike.
        var hits: [String: [String: (hit: Int, total: Int)]] = [:]
        var errors: [String: (edits: Int, words: Int)] = [:]
        var commonWordCaps: [String: Int] = [:]
        var punctuation: [String: (marks: Int, ends: Int, words: Int, flat: Int)] = [:]
        var shortMs: [String: [Double]] = [:], longMs: [String: [Double]] = [:]
        for (index, clip) in clips.enumerated() {
            if index % 100 == 0 { FileHandle.standardError.write(Data("\(index)/\(clips.count)\n".utf8)) }
            let configs: [Config]
            if case .monologue = clip.kind { configs = monologueConfigs } else if case .control = clip.kind {
                configs = nameConfigs.filter { !$0.name.contains("own term") }
            } else { configs = nameConfigs }
            for config in configs {
                guard let result = try? await engine.transcribe(fileURL: clip.url, prompt: config.prompt(clip), whisperCppTokens: config.legacy) else { continue }
                let clean = RuleCleanup.clean(result.text)
                switch clip.kind {
                case .name(let term):
                    var row = hits[config.name, default: [:]][term, default: (0, 0)]
                    row.total += 1
                    if containsWord(clean, term) { row.hit += 1 }
                    hits[config.name, default: [:]][term] = row
                    shortMs[config.name, default: []].append(result.whisperMs)
                case .control:
                    let reference = normalisedWords(clip.expected)
                    var row = errors[config.name, default: (0, 0)]
                    row.edits += editDistance(reference, normalisedWords(clean))
                    row.words += reference.count
                    errors[config.name] = row
                    commonWordCaps[config.name, default: 0] += terms.filter { containsWord(clean, $0) && !containsWord(clip.expected, $0) }.count
                    shortMs[config.name, default: []].append(result.whisperMs)
                case .monologue:
                    let words = normalisedWords(result.text).count
                    let ends = result.text.filter { ".!?".contains($0) }.count
                    var row = punctuation[config.name, default: (0, 0, 0, 0)]
                    row.marks += result.text.filter { ".,!?;:".contains($0) }.count
                    row.ends += ends
                    row.words += words
                    if Double(ends) * 100 / Double(max(words, 1)) < 3 { row.flat += 1 }
                    punctuation[config.name] = row
                    longMs[config.name, default: []].append(result.whisperMs)
                }
            }
        }

        let names = nameConfigs.map(\.name)
        print("\nNames: clips where the term came out exactly as written (\(voices.count) voices x 2 rates x templates)")
        print(pad("term", 12) + names.map { pad($0, 18, right: true) }.joined())
        for term in terms {
            print(pad(term, 12) + names.map { name in
                let row = hits[name]?[term] ?? (0, 0)
                return pad("\(row.hit)/\(row.total)", 18, right: true)
            }.joined())
        }
        print(pad("all", 12) + names.map { name in
            let rows = hits[name]?.values.map { $0 } ?? []
            let hit = rows.reduce(0) { $0 + $1.hit }, total = rows.reduce(0) { $0 + $1.total }
            return pad(String(format: "%.1f%%", 100 * Double(hit) / Double(max(total, 1))), 18, right: true)
        }.joined())

        print("\nOrdinary sentences (\(control.count) x \(voices.count * 2) clips)")
        for name in names where errors[name] != nil {
            let row = errors[name]!
            print(pad(name, 20) + String(format: "WER %.2f%%   Dictionary spelling for a common word: %d",
                                         100 * Double(row.edits) / Double(row.words), commonWordCaps[name] ?? 0))
        }

        print("\nPunctuation in Whisper's raw text, long monologues (\(monologues.count) x \(voices.count * 2) clips)")
        let reference = monologues.joined(separator: " ")
        let referenceWords = normalisedWords(reference).count
        print(pad("reference", 20) + String(format: "marks/100 words %.1f   sentence ends/100 words %.1f",
              100 * Double(reference.filter { ".,!?;:".contains($0) }.count) / Double(referenceWords),
              100 * Double(reference.filter { ".!?".contains($0) }.count) / Double(referenceWords)))
        for config in monologueConfigs {
            guard let row = punctuation[config.name] else { continue }
            print(pad(config.name, 20) + String(format: "marks/100 words %.1f   sentence ends/100 words %.1f   near-unpunctuated clips %d",
                  100 * Double(row.marks) / Double(row.words), 100 * Double(row.ends) / Double(row.words), row.flat))
        }

        print("\nWhisper time per clip, ms (median / worst)")
        for name in names {
            print(pad(name, 20) + "short " + stats(shortMs[name] ?? []))
        }
        for config in monologueConfigs {
            print(pad(config.name, 20) + "long  " + stats(longMs[config.name] ?? []))
        }
        let safe = engine.shutDown()
        fflush(stdout)
        if safe { exit(0) }
        _exit(0)
    }

    // MARK: - Fixtures

    static func synthesise(into folder: URL, voices: [String], rates: [(String, Int?)]) -> [Clip] {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var clips: [Clip] = []
        var jobs: [(URL, String, Int?, String)] = []
        func add(_ name: String, _ kind: Clip.Kind, voice: String, rate: (String, Int?), said: String, expected: String) {
            let url = folder.appendingPathComponent("\(name)_\(voice)_\(rate.0).wav")
            if !FileManager.default.fileExists(atPath: url.path) { jobs.append((url, voice, rate.1, said)) }
            clips.append(Clip(kind: kind, url: url, expected: expected))
        }
        for voice in voices {
            for rate in rates {
                for (t, term) in terms.enumerated() {
                    for key in templates.keys.sorted() where term == "Jott" || !jotOnly.contains(key) {
                        let template = templates[key]!
                        add("name\(t)_\(key)", .name(term), voice: voice, rate: rate,
                            said: String(format: template, spoken[term] ?? term), expected: String(format: template, term))
                    }
                }
                for (i, sentence) in control.enumerated() {
                    add("control\(i)", .control, voice: voice, rate: rate, said: sentence, expected: sentence)
                }
                for (i, text) in monologues.enumerated() {
                    add("monologue\(i)", .monologue, voice: voice, rate: rate, said: text, expected: text)
                }
            }
        }
        if !jobs.isEmpty { FileHandle.standardError.write(Data("synthesising \(jobs.count) clips with say -o\n".utf8)) }
        DispatchQueue.concurrentPerform(iterations: jobs.count) { i in
            let (url, voice, rate, text) = jobs[i]
            let partial = url.appendingPathExtension("part")
            var args = ["-v", voice, "-o", partial.path, "--file-format=WAVE", "--data-format=LEI16@16000"]
            if let rate { args += ["-r", String(rate)] }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            process.arguments = args + [text]
            guard (try? process.run()) != nil else { return }
            process.waitUntilExit()
            if process.terminationStatus == 0 { try? FileManager.default.moveItem(at: partial, to: url) }
        }
        return clips.filter { FileManager.default.fileExists(atPath: $0.url.path) }
    }

    // MARK: - Scoring

    static func containsWord(_ text: String, _ word: String) -> Bool {
        var searchRange = text.startIndex..<text.endIndex
        while let range = text.range(of: word, range: searchRange) {
            let before = range.lowerBound == text.startIndex ? nil : text[text.index(before: range.lowerBound)]
            let after = range.upperBound == text.endIndex ? nil : text[range.upperBound]
            if !(before?.isLetter ?? false || before?.isNumber ?? false), !(after?.isLetter ?? false || after?.isNumber ?? false) { return true }
            searchRange = range.upperBound..<text.endIndex
        }
        return false
    }

    static func normalisedWords(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "'") })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'")) }
            .filter { !$0.isEmpty }
    }

    static func editDistance(_ a: [String], _ b: [String]) -> Int {
        var row = Array(0...b.count)
        for i in 1...max(a.count, 1) where !a.isEmpty {
            var previous = row[0]
            row[0] = i
            for j in stride(from: 1, through: b.count, by: 1) {
                let current = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
                previous = current
            }
        }
        return a.isEmpty ? b.count : row[b.count]
    }

    static func stats(_ values: [Double]) -> String {
        guard !values.isEmpty else { return "-" }
        let sorted = values.sorted()
        return String(format: "%.0f / %.0f", sorted[sorted.count / 2], sorted.last!)
    }

    static func pad(_ text: String, _ width: Int, right: Bool = false) -> String {
        let padding = String(repeating: " ", count: max(0, width - text.count))
        return right ? padding + text : text + padding
    }
}
