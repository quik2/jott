import Foundation

// Pure functions behind Home: periods, stats, the sparkline, copy that reacts
// to the user's data, day grouping and search. No UI, easy to unit test.

struct PeriodStats: Equatable {
    var words: Int
    /// nil when no entry in the period has an audio length.
    var wordsPerMinute: Int?
    /// Minutes saved versus typing the same words at 40 wpm.
    var minutesSaved: Double
    var count: Int

    static let typingWPM = 40.0
}

enum JotInsights {
    // MARK: Periods

    static func entries(_ all: [DictationEntry], in period: StatsPeriod, now: Date,
                        calendar: Calendar = .current) -> [DictationEntry] {
        switch period {
        case .all: return all
        case .today:
            let start = calendar.startOfDay(for: now)
            return all.filter { $0.date >= start }
        case .week:
            // Rolling seven days including today, which is what "this week" means to a person.
            let start = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now))!
            return all.filter { $0.date >= start }
        }
    }

    /// Speaking speed counts time spent speaking, not time the microphone
    /// was open: `speechSeconds` (silence left out) when the entry has it,
    /// else the recording's length. An entry whose rate is still outside
    /// what people can say (`plausibleWPM`; an older entry that was mostly
    /// silence, a recording cut short) is left out of the speed and the time
    /// saved, and counts toward words only, like an entry with no length.
    static let plausibleWPM: ClosedRange<Double> = 40...400

    static func speakingSeconds(of entry: DictationEntry) -> Double? {
        // A measured speech time of (almost) nothing means the speech was
        // quieter than the floor, not that none was spoken: use the length.
        let speech = entry.speechSeconds.flatMap { $0 > 0.25 ? $0 : nil }
        guard let seconds = speech ?? entry.audioSeconds, seconds > 0.5, entry.words > 0 else { return nil }
        let rate = Double(entry.words) / (seconds / 60)
        return plausibleWPM.contains(rate) ? seconds : nil
    }

    static func stats(for entries: [DictationEntry]) -> PeriodStats {
        let words = entries.reduce(0) { $0 + $1.words }
        let timed = entries.compactMap { entry in speakingSeconds(of: entry).map { (entry.words, $0) } }
        let timedWords = timed.reduce(0) { $0 + $1.0 }
        let timedSeconds = timed.reduce(0.0) { $0 + $1.1 }
        let wpm: Int? = timedSeconds > 0 ? Int((Double(timedWords) / (timedSeconds / 60)).rounded()) : nil
        // Typing time minus speaking time; untimed entries assume a typical 150 wpm.
        let speakingMinutes = timedSeconds / 60 + Double(words - timedWords) / 150
        let saved = max(0, Double(words) / PeriodStats.typingWPM - speakingMinutes)
        return PeriodStats(words: words, wordsPerMinute: wpm, minutesSaved: saved, count: entries.count)
    }

    // MARK: Sparkline

    struct DayBar: Identifiable, Equatable {
        let day: Date
        let words: Int
        var id: Date { day }
    }

    /// Words per day for the last seven days, oldest first, today last.
    static func lastSevenDays(_ all: [DictationEntry], now: Date, calendar: Calendar = .current) -> [DayBar] {
        let today = calendar.startOfDay(for: now)
        return (0..<7).reversed().map { offset in
            let day = calendar.date(byAdding: .day, value: -offset, to: today)!
            let next = calendar.date(byAdding: .day, value: 1, to: day)!
            let words = all.lazy.filter { $0.date >= day && $0.date < next }.reduce(0) { $0 + $1.words }
            return DayBar(day: day, words: words)
        }
    }

    // MARK: Copy

    static func greeting(firstName: String, now: Date, calendar: Calendar = .current) -> String {
        let hour = calendar.component(.hour, from: now)
        let part: String
        switch hour {
        case 5..<12: part = "Good morning"
        case 12..<17: part = "Good afternoon"
        default: part = "Good evening"
        }
        return firstName.isEmpty ? part : "\(part), \(firstName)"
    }

    /// Consecutive days with at least one dictation, ending today or yesterday.
    /// Walks back from today through the entries newest first and stops at
    /// the first day without one, so a long history costs no more than a
    /// short one (it used to work out the day of every entry ever made).
    static func dayStreak(_ all: [DictationEntry], now: Date, calendar: Calendar = .current) -> Int {
        let entries = newestFirst(all)
        var index = 0
        /// Whether any entry falls in [start, end). Days are asked newest first.
        func hasEntry(from start: Date, before end: Date) -> Bool {
            while index < entries.count, entries[index].date >= end { index += 1 }
            return index < entries.count && entries[index].date >= start
        }
        var day = calendar.startOfDay(for: now)
        var end = calendar.date(byAdding: .day, value: 1, to: day)!
        if !hasEntry(from: day, before: end) {
            end = day
            day = calendar.date(byAdding: .day, value: -1, to: day)!
        }
        var streak = 0
        while hasEntry(from: day, before: end) {
            streak += 1
            end = day
            day = calendar.date(byAdding: .day, value: -1, to: day)!
        }
        return streak
    }

    /// History is kept newest first; sort only when it is not.
    static func newestFirst(_ entries: [DictationEntry]) -> [DictationEntry] {
        zip(entries, entries.dropFirst()).allSatisfy({ $0.date >= $1.date })
            ? entries : entries.sorted { $0.date > $1.date }
    }

    // MARK: Formatting

    static func formatNumber(_ n: Int) -> String {
        n.formatted(.number.grouping(.automatic))
    }

    /// "38" + "min", "1 h 12" + "min", "4" + "h".
    static func savedParts(_ minutes: Double) -> (value: String, unit: String) {
        let m = Int(minutes.rounded())
        if m < 60 { return ("\(m)", "min") }
        let h = m / 60, r = m % 60
        if r == 0 || h >= 10 { return ("\(h)", h == 1 ? "hr" : "hr") }
        return ("\(h) h \(r)", "min")
    }

    static func spelled(_ n: Int) -> String {
        guard n <= 10 else { return "\(n)" }
        let f = NumberFormatter()
        f.numberStyle = .spellOut
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    // MARK: Grouping

    struct DayGroup: Identifiable, Equatable {
        let day: Date
        let title: String
        let entries: [DictationEntry]
        var id: Date { day }
    }

    static func groupByDay(_ entries: [DictationEntry], now: Date, calendar: Calendar = .current) -> [DayGroup] {
        var groups: [DayGroup] = []
        // The day being filled: its start, its end and its entries. A day's
        // start is worked out once, not once per entry.
        var current: (day: Date, end: Date, items: [DictationEntry])?
        func close() {
            if let c = current { groups.append(DayGroup(day: c.day, title: dayTitle(c.day, now: now, calendar: calendar), entries: c.items)) }
        }
        for e in newestFirst(entries) {
            if let c = current, e.date >= c.day, e.date < c.end {
                current!.items.append(e)
            } else {
                close()
                let day = calendar.startOfDay(for: e.date)
                current = (day, calendar.date(byAdding: .day, value: 1, to: day)!, [e])
            }
        }
        close()
        return groups
    }

    static func dayTitle(_ day: Date, now: Date, calendar: Calendar = .current) -> String {
        let today = calendar.startOfDay(for: now)
        if day == today { return "Today" }
        if day == calendar.date(byAdding: .day, value: -1, to: today) { return "Yesterday" }
        let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: now)
        let withinWeek = day > calendar.date(byAdding: .day, value: -7, to: today)!
        return DayTitleFormatters.string(from: day, template: withinWeek ? "EEEE" : (sameYear ? "EEEEMMMMd" : "MMMMdyyyy"))
    }

    // MARK: Search

    /// Case- and diacritic-insensitive. Every whitespace-separated term must match.
    static func matches(_ entry: DictationEntry, query: String) -> Bool {
        let terms = searchTerms(query)
        guard !terms.isEmpty else { return true }
        let haystack = entry.text + " " + (entry.appName ?? "")
        return terms.allSatisfy { haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    static func searchTerms(_ query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// Ranges of every term in `text`, for highlighting.
    static func matchRanges(in text: String, query: String) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = []
        for term in searchTerms(query) {
            var start = text.startIndex
            while start < text.endIndex,
                  let r = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], range: start..<text.endIndex) {
                out.append(r)
                start = r.upperBound
            }
        }
        return out
    }
}

/// One `DateFormatter` per template, made once: a history of a year has
/// hundreds of day headings, and making a formatter costs far more than
/// using one.
private enum DayTitleFormatters {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: DateFormatter] = [:]

    /// The system's locale, calendar and time zone, as a new formatter has;
    /// a change to any of them makes a new one.
    static func string(from day: Date, template: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        let key = [template, Locale.current.identifier, TimeZone.current.identifier,
                   "\(Calendar.current.identifier)"].joined(separator: "|")
        let formatter: DateFormatter
        if let hit = cache[key] {
            formatter = hit
        } else {
            formatter = DateFormatter()
            formatter.setLocalizedDateFormatFromTemplate(template)
            cache[key] = formatter
        }
        return formatter.string(from: day)
    }
}
