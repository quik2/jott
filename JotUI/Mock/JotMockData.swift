import Foundation

// Invented, realistic dictations for the preview. None of this is anyone's real
// data. A seeded generator keeps every launch (and every screenshot) identical.

enum JotMockState: String {
    case new, typical, heavy
    /// About 5,000 dictations over a year: for measuring speed, not for looks.
    case huge
}

struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

enum JotMockData {
    struct App { let name: String; let bundleID: String }

    static let mail = App(name: "Mail", bundleID: "com.apple.mail")
    static let messages = App(name: "Messages", bundleID: "com.apple.MobileSMS")
    static let notes = App(name: "Notes", bundleID: "com.apple.Notes")
    static let slack = App(name: "Slack", bundleID: "com.tinyspeck.slackmacgap")
    static let safari = App(name: "Safari", bundleID: "com.apple.Safari")
    static let xcode = App(name: "Xcode", bundleID: "com.apple.dt.Xcode")
    static let pages = App(name: "Pages", bundleID: "com.apple.iWork.Pages")
    static let reminders = App(name: "Reminders", bundleID: "com.apple.reminders")
    static let calendar = App(name: "Calendar", bundleID: "com.apple.iCal")
    static let terminal = App(name: "Terminal", bundleID: "com.apple.Terminal")

    static let short: [(String, App)] = [
        ("Sounds good, see you at six.", messages),
        ("On my way, ten minutes out.", messages),
        ("Can you send me the deck before the call?", slack),
        ("Thanks Priya, this is exactly what I needed.", slack),
        ("Pick up oat milk, coffee filters and batteries.", reminders),
        ("Looks great to me. Ship it.", slack),
        ("Happy birthday Marco! Hope the year ahead is a good one.", messages),
        ("Running five minutes late, start without me.", slack),
        ("best ramen near Fernwick open late", safari),
        ("Dentist moved to Thursday at 3:30.", calendar),
        ("Rename the build step to bundle and keep the cache key.", terminal),
        ("Yes please, Saturday morning works.", messages),
    ]

    static let medium: [(String, App)] = [
        ("Hi Dana, thanks for the quick turnaround on the contract. I made two small edits in section four, mostly wording. If those look fine to you, I'm happy to sign this week.", mail),
        ("Quick update on onboarding: the new checklist cut setup time roughly in half for the last three customers. I'd like to roll it out to everyone on Monday unless anyone has concerns.", slack),
        ("Idea for the garden: move the tomatoes to the south bed next spring and put the herbs where they were. They got too much shade by the fence this year.", notes),
        ("This function retries the upload three times with a short backoff, then gives up and surfaces the error to the caller instead of swallowing it.", xcode),
        ("Hey team, reminder that Friday is a half day. Please wrap up anything customer facing by noon and leave a short handoff note in the channel.", slack),
        ("Book notes: the chapter on habits argues that environment matters more than willpower. Make the good choice the easy one and the bad choice slightly annoying.", notes),
        ("Hi Sam, I'm sorry I missed your call earlier. Tomorrow after two works for me, or Thursday morning if that is easier for you.", mail),
        ("For the recipe, double the garlic, use half the salt, and let the dough rest for at least an hour before rolling it out.", notes),
        ("Could you take a look at the pricing page copy when you get a chance? I think the second paragraph is trying to say too many things at once.", slack),
        ("Trip plan: fly into Lisbon on the 14th, two nights there, then the train to Porto. Need to book the hotel near the river and the cooking class.", notes),
        ("Let's keep the meeting to twenty five minutes and use the last five for questions. I'll share the agenda in the invite.", mail),
        ("The flaky test was a timezone issue. It assumed the machine was on UTC, so I pinned the calendar in the fixture and it has passed fifty runs in a row.", slack),
    ]

    static let long: [(String, App)] = [
        ("Hi everyone, here is where we landed after Tuesday's review. We are keeping the launch date, but we are moving the import feature to the following release so it gets the testing it deserves. Design will finalize the empty states by Friday, engineering will freeze features on the 18th, and support will get a walkthrough the week before launch. If you own one of these pieces and the date does not work, tell me today rather than next week. Thanks for the honest conversation, it made this a lot easier to decide.", mail),
        ("Journal. Long day but a good one. The morning run was slow and I almost turned around at the bridge, but I kept going and the second half felt easy. Lunch with Mom, who is finally taking the watercolor class she has talked about for years. In the afternoon I cleared the backlog of small fixes that had been nagging me, and then I sat outside for a while without my phone, which I should do more often. Tomorrow: call the landlord about the window, and start the proposal draft before checking email.", notes),
        ("Feedback on the draft. The opening is strong and the story about the first customer lands well. The middle section loses momentum because it lists every feature instead of picking the two that matter most. I would cut the comparison table entirely and replace it with one short paragraph on why this is different. The ending asks for too many things; pick one clear next step. Overall this is close, maybe one more pass.", pages),
        ("Notes from the call with the school. Pickup is moving to the side entrance starting next month because of the construction. The fall conference is on the 9th, and they asked parents to sign up for a slot online by the end of the week. The science fair project needs a one page summary and a poster, due the Friday before break. Sofia wants to do something with plants and light, which sounds fun and manageable.", notes),
    ]

    static func entries(for state: JotMockState, now: Date = Date(), calendar: Calendar = .current) -> [DictationEntry] {
        switch state {
        case .new: return []
        case .typical:
            var entries = withOriginals(generate(days: 21, perDay: 4...10, longChance: 0.12, seed: 42, now: now, calendar: calendar))
            // One dictation that came back empty and can be retried, recent
            // enough to sit near the top of History.
            entries.append(DictationEntry(id: UUID(uuidString: "0B9C0000-0000-4000-8000-00000000E001")!,
                                          date: now.addingTimeInterval(-25 * 60), text: "",
                                          appName: notes.name, appBundleID: notes.bundleID,
                                          audioSeconds: 6.4, words: 0, status: .nothingHeard, canRetry: true))
            return entries.sorted { $0.date > $1.date }
        case .heavy:
            return withOriginals(generate(days: 45, perDay: 6...18, longChance: 0.22, seed: 7, now: now, calendar: calendar))
        case .huge:
            return withOriginals(generate(days: 365, perDay: 12...18, longChance: 0.22, seed: 11, now: now, calendar: calendar))
        }
    }

    /// The text a retried mock entry gets.
    static let retriedSentence = "Add the pottery class to the calendar for Wednesday evenings starting next week."

    /// Two entries whose speech had fillers that cleanup removed: the newest
    /// one and the newest long one (the one `--expand-first` opens).
    private static func withOriginals(_ entries: [DictationEntry]) -> [DictationEntry] {
        guard !entries.isEmpty else { return entries }
        var picks: Set<Int> = [0]
        if let long = entries.firstIndex(where: { $0.words > 40 }) { picks.insert(long) }
        return entries.enumerated().map { index, e in
            guard picks.contains(index) else { return e }
            return DictationEntry(id: e.id, date: e.date, text: e.text, appName: e.appName, appBundleID: e.appBundleID,
                                  audioSeconds: e.audioSeconds, words: e.words, rawText: withFillers(e.text))
        }
    }

    /// "Looks great to me. Ship it." -> "Um, looks great to me. Uh, ship it."
    static func withFillers(_ text: String) -> String {
        var words = text.split(separator: " ").map(String.init)
        guard let first = words.first else { return text }
        words[0] = first.prefix(1).lowercased() + first.dropFirst()
        let middle = words.count / 2
        if middle > 0, middle < words.count { words.insert("uh, like,", at: middle) }
        return "Um, " + words.joined(separator: " ")
    }

    static let replacements: [DictionaryReplacement] = [
        DictionaryReplacement(heard: "ana is", written: "Anaïs"),
        DictionaryReplacement(heard: "my address", written: "12 Example Street, Springfield"),
        DictionaryReplacement(heard: "on it reply",
                              written: "Thanks for the note. I\u{2019}m on it and will send you an update by the end of the day tomorrow."),
    ]

    private static func generate(days: Int, perDay: ClosedRange<Int>, longChance: Double, seed: UInt64,
                                 now: Date, calendar: Calendar) -> [DictationEntry] {
        var rng = SeededRandom(seed: seed)
        var out: [DictationEntry] = []
        let today = calendar.startOfDay(for: now)
        for dayOffset in 0..<days {
            // Skip a few days so the sparkline and streaks look human.
            if dayOffset > 0, dayOffset % 6 == 3, Double.random(in: 0...1, using: &rng) < 0.7 { continue }
            let day = calendar.date(byAdding: .day, value: -dayOffset, to: today)!
            var count = Int.random(in: perDay, using: &rng)
            var latest = dayOffset == 0 ? now.addingTimeInterval(-90) : day.addingTimeInterval(22 * 3600)
            if dayOffset == 0 {
                // Today only has as many dictations as fit before "now".
                count = max(1, min(count, Int(now.timeIntervalSince(day) / 3600 / 1.6)))
            }
            var times: [Date] = []
            for _ in 0..<count {
                let earliest = day.addingTimeInterval(8 * 3600)
                guard latest > earliest else { break }
                let t = Date(timeIntervalSince1970: Double.random(in: earliest.timeIntervalSince1970...latest.timeIntervalSince1970, using: &rng))
                times.append(t)
            }
            times.sort(by: >)
            var usedToday = Set<String>()
            for t in times {
                let roll = Double.random(in: 0...1, using: &rng)
                let pick: (String, App)
                if roll < longChance { pick = long.randomElement(using: &rng)! }
                else if roll < 0.55 { pick = medium.randomElement(using: &rng)! }
                else { pick = short.randomElement(using: &rng)! }
                // Nobody says the exact same thing twice in a day.
                guard usedToday.insert(pick.0).inserted else { continue }
                let words = DictationEntry.countWords(pick.0)
                let wpm = Double.random(in: 128...168, using: &rng)
                // A few old entries predate audio-length tracking.
                let seconds: Double? = (dayOffset > 30 && roll > 0.8) ? nil : Double(words) / wpm * 60 + 0.6
                let noApp = Double.random(in: 0...1, using: &rng) < 0.05
                out.append(DictationEntry(id: UUID(uuid: uuid(&rng)), date: t, text: pick.0,
                                          appName: noApp ? nil : pick.1.name, appBundleID: noApp ? nil : pick.1.bundleID,
                                          audioSeconds: seconds, words: words))
                latest = t.addingTimeInterval(-60)
            }
            _ = latest
        }
        return out.sorted { $0.date > $1.date }
    }

    private static func uuid(_ rng: inout SeededRandom) -> uuid_t {
        let a = rng.next(), b = rng.next()
        return withUnsafeBytes(of: (a, b)) { raw in
            raw.load(as: uuid_t.self)
        }
    }

    static let words: [String] = ["Ingrid", "Jott", "Kubernetes", "Priya Raman", "SwiftUI", "Okonkwo",
                                  "Fernwick", "Figma", "Postgres", "Anaïs", "TestFlight", "Mbappé",
                                  "Linear", "Tailscale"]

    static let heavyWords: [String] = words + ["gRPC", "Zustand", "pnpm", "Siobhán", "Xiaoling", "Nguyễn",
                                               "Roadmap Q3", "WWDC", "Notion", "Vercel", "Supabase", "OKRs",
                                               "Dr. Abernathy", "Kafka", "Redis", "Vite", "Ollama", "Paraguay"]

    static let microphones: [MicrophoneDevice] = [
        MicrophoneDevice(id: "builtin", name: "MacBook Pro Microphone"),
        MicrophoneDevice(id: "airpods", name: "AirPods Pro"),
        MicrophoneDevice(id: "shure", name: "Shure MV7+"),
    ]

    static let tryItSentence = "Testing, testing. This is my first dictation with Jott, and it already feels faster than typing."
}
