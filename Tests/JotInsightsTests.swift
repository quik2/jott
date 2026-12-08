import Foundation

/// Home's day headings and streak. Both walk history once, newest first; they
/// must give the same answer as working out every entry's day.
enum JotInsightsTests {
    static func run() {
        groupsMatchEveryEntrysDay()
        groupsSortWhenHistoryIsNotNewestFirst()
        streakMatchesEveryEntrysDay()
        streakStartsYesterdayWhenTodayIsEmpty()
        dayTitlesStayTheSame()
    }

    private static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }

    /// Noon on 2026-03-10 in Los Angeles (DST starts 2026-03-08: days of 23 h are inside the range).
    private static let now = Date(timeIntervalSince1970: 1_773_169_200)

    private static func entry(daysAgo: Int, hour: Int) -> DictationEntry {
        let day = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: now))!
        let date = calendar.date(bySettingHour: hour, minute: 7, second: 0, of: day)!
        return DictationEntry(date: date, text: "x", audioSeconds: 1, words: 1)
    }

    /// History over 40 days, newest first, with gaps and dictations right
    /// after midnight and right before it.
    private static func history() -> [DictationEntry] {
        var out: [DictationEntry] = []
        for daysAgo in 0..<40 where daysAgo % 7 != 5 {
            for k in 0..<(daysAgo * 5 % 4) {
                out.append(entry(daysAgo: daysAgo, hour: [0, 23, 9, 14][(daysAgo + k) % 4]))
            }
        }
        return out.sorted { $0.date > $1.date }
    }

    private static func groupsMatchEveryEntrysDay() {
        let all = history()
        let groups = JotInsights.groupByDay(all, now: now, calendar: calendar)
        let expectedDays = all.map { calendar.startOfDay(for: $0.date) }.reduce(into: [Date]()) { days, d in
            if days.last != d { days.append(d) }
        }
        TestSupport.expectEqual(groups.map(\.day), expectedDays)
        for group in groups {
            TestSupport.expect(group.entries.allSatisfy { calendar.startOfDay(for: $0.date) == group.day },
                               "every entry is under its own day")
        }
        TestSupport.expectEqual(groups.flatMap(\.entries).map(\.id), all.map(\.id))
    }

    private static func groupsSortWhenHistoryIsNotNewestFirst() {
        let all = history()
        let oldestFirst = Array(all.reversed())
        TestSupport.expectEqual(JotInsights.groupByDay(oldestFirst, now: now, calendar: calendar).flatMap(\.entries).map(\.id),
                                all.map(\.id))
    }

    /// The old way: every entry's day in a set, then count back from today.
    private static func referenceStreak(_ all: [DictationEntry]) -> Int {
        let days = Set(all.map { calendar.startOfDay(for: $0.date) })
        var day = calendar.startOfDay(for: now)
        if !days.contains(day) { day = calendar.date(byAdding: .day, value: -1, to: day)! }
        var streak = 0
        while days.contains(day) {
            streak += 1
            day = calendar.date(byAdding: .day, value: -1, to: day)!
        }
        return streak
    }

    private static func streakMatchesEveryEntrysDay() {
        let all = history()
        TestSupport.expectEqual(JotInsights.dayStreak(all, now: now, calendar: calendar), referenceStreak(all))
        // Thirty days in a row, across the clock change.
        let run = (0..<30).map { entry(daysAgo: $0, hour: 9) }
        TestSupport.expectEqual(JotInsights.dayStreak(run, now: now, calendar: calendar), 30)
        TestSupport.expectEqual(JotInsights.dayStreak(run.reversed(), now: now, calendar: calendar), 30)
        TestSupport.expectEqual(JotInsights.dayStreak([], now: now, calendar: calendar), 0)
    }

    private static func streakStartsYesterdayWhenTodayIsEmpty() {
        let days = [1, 1, 2, 3, 5].map { entry(daysAgo: $0, hour: 20) }
        TestSupport.expectEqual(JotInsights.dayStreak(days, now: now, calendar: calendar), 3)
        // Nothing today or yesterday: no streak, however long it was before.
        let old = (2..<10).map { entry(daysAgo: $0, hour: 8) }
        TestSupport.expectEqual(JotInsights.dayStreak(old, now: now, calendar: calendar), 0)
    }

    private static func dayTitlesStayTheSame() {
        let today = calendar.startOfDay(for: now)
        TestSupport.expectEqual(JotInsights.dayTitle(today, now: now, calendar: calendar), "Today")
        TestSupport.expectEqual(JotInsights.dayTitle(calendar.date(byAdding: .day, value: -1, to: today)!,
                                                     now: now, calendar: calendar), "Yesterday")
        // Older days: the same text a new formatter gives, made once and reused.
        for (daysAgo, template) in [(3, "EEEE"), (20, "EEEEMMMMd"), (400, "MMMMdyyyy")] {
            let day = calendar.date(byAdding: .day, value: -daysAgo, to: today)!
            let f = DateFormatter()
            f.setLocalizedDateFormatFromTemplate(template)
            let expected = f.string(from: day)
            TestSupport.expectEqual(JotInsights.dayTitle(day, now: now, calendar: calendar), expected)
            TestSupport.expectEqual(JotInsights.dayTitle(day, now: now, calendar: calendar), expected)
        }
    }
}
