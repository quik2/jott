import Foundation

/// The offline accuracy pass: 40 sentences in three synthetic voices (120
/// files), through the app's own engine and cleanup (`Tools/TranscribeTest`).
/// Reports the word error rate after cleanup and every sentence where
/// cleanup dropped a word that is not a filler. Synthetic voices are not a
/// real user's voice: this checks the pipeline, not how well it hears people.
enum Accuracy {
    static let sentences: [String] = [
        "Can you send me the notes from this morning's meeting?",
        "I think we should move the launch to the end of the month.",
        "The new design looks great, but the buttons feel a little small.",
        "Let's grab coffee after the review and talk about the roadmap.",
        "Please remind me to call my sister when I get home.",
        "Um, I'm not sure the numbers in the second chart are right.",
        "The train was late again, so I missed the first half of the talk.",
        "Could you add a short summary at the top of the document?",
        "We need to order more paper for the printer upstairs.",
        "So, uh, the main problem is that the app forgets your settings.",
        "My flight lands at seven, so dinner might be a bit late.",
        "Thanks for the feedback, I will update the proposal tonight.",
        "The weather is perfect for a long walk along the beach.",
        "Make sure the backup finishes before you restart the server.",
        "I really liked the second option, it felt much calmer.",
        "Like, honestly, the old version was faster to use.",
        "Our team finished the migration two days ahead of schedule.",
        "Don't forget to water the tomatoes while I'm away.",
        "The library closes early on Sundays during the summer.",
        "Can we push our call to tomorrow afternoon instead?",
        "I'd like to book a table for four on Friday evening.",
        "The documentation should explain how the sync works.",
        "Er, I think the password reset email never arrived.",
        "She said the package would arrive sometime next week.",
        "Let me know if you need anything else from me today.",
        "The kids want pancakes for breakfast again.",
        "We should test the new build on the older laptops too.",
        "Honestly I have no idea where I put my keys.",
        "The quarterly results were better than we expected.",
        "Please turn off the lights when you leave the office.",
        "Uh, can you check whether the invoice was paid?",
        "I'm going to take Friday off to visit my parents.",
        "The museum has a new exhibit about ancient maps.",
        "Write down three things you want to finish this week.",
        "The meeting room on the second floor is free at noon.",
        "My phone keeps disconnecting from the car's speakers.",
        "We could try the Italian place around the corner.",
        "Um, so, the bug only happens when the window is minimized.",
        "Remember that the deadline for the grant is Monday.",
        "This paragraph needs a clearer opening sentence.",
    ]

    /// Fillers cleanup is allowed to remove.
    static let fillers: Set<String> = ["um", "uh", "er", "erm", "uhm", "like", "so", "you", "know", "honestly"]

    static func run(source: URL, fixtures: Fixtures) -> Int32 {
        var made: [(Fixture, Voice)] = []
        do {
            for (i, sentence) in sentences.enumerated() {
                for voice in Voice.allCases {
                    let f = try fixtures.speech("acc-\(i)-\(voice.rawValue)", voice, sentence)
                    made.append((f, voice))
                }
            }
        } catch {
            log("could not make the fixtures: \(error)")
            return 1
        }
        guard Session.run("/usr/bin/make", ["-C", source.path, "transcribe-test-build"]) == 0 else {
            log("make transcribe-test-build failed")
            return 1
        }
        let tool = source.appendingPathComponent("build/TranscribeTest").path
        let model = source.appendingPathComponent("models/ggml-large-v3-turbo-q8_0.bin").path
        let vad = source.appendingPathComponent("models/ggml-silero-v5.1.2.bin").path
        var output = ""
        let status = Session.run(tool, ["--model", model, "--vad", vad, "--json"] + made.map(\.0.url.path), output: &output)
        guard status == 0 else {
            log("TranscribeTest failed (\(status))")
            return 1
        }
        var byFile: [String: [String: Any]] = [:]
        for line in output.split(separator: "\n") {
            if let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
               let file = object["file"] as? String {
                byFile[file] = object
            }
        }

        var totalErrors = 0, totalWords = 0
        var perVoice: [Voice: (errors: Int, words: Int)] = [:]
        var dropped: [String] = []
        var worst: [(Double, String)] = []
        for (fixture, voice) in made {
            guard let result = byFile[fixture.url.lastPathComponent] else {
                dropped.append("\(fixture.name): no result")
                continue
            }
            let clean = result["clean"] as? String ?? ""
            let raw = result["raw"] as? String ?? ""
            // Reference: what was said, without its fillers (cleanup is meant to take those out).
            let reference = Words.normalize(fixture.spoken).filter { !["um", "uh", "er"].contains($0) }
            let hypothesis = Words.normalize(clean)
            let errors = Words.errors(reference: reference, hypothesis: hypothesis)
            totalErrors += errors
            totalWords += reference.count
            perVoice[voice, default: (0, 0)].errors += errors
            perVoice[voice, default: (0, 0)].words += reference.count
            if errors > 0 {
                worst.append((Double(errors) / Double(reference.count), "\(fixture.name): \"\(clean)\""))
            }
            // Words Whisper heard that cleanup took out, other than fillers.
            var remaining = hypothesis
            var removed: [String] = []
            for word in Words.normalize(raw) {
                if let index = remaining.firstIndex(of: word) { remaining.remove(at: index) } else { removed.append(word) }
            }
            let real = removed.filter { !fillers.contains($0) }
            if !real.isEmpty {
                dropped.append("\(fixture.name): cleanup removed \(real.joined(separator: ", ")) from \"\(raw)\"")
            }
        }
        print("")
        print("Offline accuracy: \(made.count) files (\(sentences.count) sentences x \(Voice.allCases.count) synthetic voices)")
        print(String(format: "  word error rate after cleanup: %.2f%% (%d errors in %d words)",
                     100 * Double(totalErrors) / Double(max(1, totalWords)), totalErrors, totalWords))
        for voice in Voice.allCases {
            let v = perVoice[voice] ?? (0, 0)
            print(String(format: "  %@: %.2f%%", voice.rawValue, 100 * Double(v.errors) / Double(max(1, v.words))))
        }
        print("  sentences with errors: \(worst.count)")
        for (_, line) in worst.sorted(by: { $0.0 > $1.0 }) { print("    \(line)") }
        print("  cleanup removed a real word: \(dropped.isEmpty ? "never" : "\(dropped.count) times")")
        for line in dropped { print("    \(line)") }
        return 0
    }
}
