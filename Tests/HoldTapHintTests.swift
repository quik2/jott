import Foundation

/// A tap of the hold key and the rate limit on its hint
/// (Sources/ShortcutCore/HoldTapHint.swift), with an injected clock and store.
enum HoldTapHintTests {
    static func run() {
        tapOrHold()
        twicePerDay()
        aMinuteApart()
        newDayResets()
        retiredAfterFiftyTypedDictations()
        userDefaultsStore()
    }

    private final class MemoryStore: HoldHintStoring {
        var lastShown: Date?
        var shownDay: String?
        var shownOnDay = 0
        var typedDictations = 0
    }

    private static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }

    /// 2026-12-07 09:00 Pacific, plus `offset` seconds.
    private static func at(_ offset: TimeInterval) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 9))!.addingTimeInterval(offset)
    }

    private static func policy(_ store: MemoryStore, _ now: Date) -> HoldHintPolicy {
        HoldHintPolicy(store: store, calendar: calendar, now: { now })
    }

    private static func tapOrHold() {
        TestSupport.expect(HoldTap.isTap(heldFor: 0.05, wasChord: false), "A quick press is a tap")
        TestSupport.expect(HoldTap.isTap(heldFor: 0.299, wasChord: false), "Just under 0.3 s is a tap")
        TestSupport.expect(!HoldTap.isTap(heldFor: 0.3, wasChord: false), "0.3 s is a hold")
        TestSupport.expect(!HoldTap.isTap(heldFor: 2, wasChord: false), "A dictation is not a tap")
        TestSupport.expect(!HoldTap.isTap(heldFor: 0.1, wasChord: true), "Part of a chord is not a tap")
        TestSupport.expect(!HoldTap.isTap(heldFor: -1, wasChord: false), "A clock that went backwards is not a tap")
    }

    private static func twicePerDay() {
        let store = MemoryStore()
        TestSupport.expect(policy(store, at(0)).shouldShow(), "First tap of the day")
        policy(store, at(0)).recordShown()
        TestSupport.expect(policy(store, at(120)).shouldShow(), "Second, two minutes later")
        policy(store, at(120)).recordShown()
        TestSupport.expect(!policy(store, at(3600)).shouldShow(), "Never a third time that day")
        TestSupport.expect(!policy(store, at(14 * 3600)).shouldShow(), "Not even late in the evening")
    }

    private static func aMinuteApart() {
        let store = MemoryStore()
        policy(store, at(0)).recordShown()
        TestSupport.expect(!policy(store, at(59)).shouldShow(), "Not within 60 seconds")
        TestSupport.expect(policy(store, at(60)).shouldShow(), "Again after a minute")
    }

    private static func newDayResets() {
        let store = MemoryStore()
        policy(store, at(0)).recordShown()
        policy(store, at(100)).recordShown()
        // 2026-12-08 00:00:30 Pacific: a new calendar day.
        let tomorrow = at(15 * 3600 + 30)
        TestSupport.expect(policy(store, tomorrow).shouldShow(), "A new day starts the count again")
        policy(store, tomorrow).recordShown()
        TestSupport.expectEqual(store.shownOnDay, 1)
        TestSupport.expectEqual(store.shownDay, "2026-12-08")
    }

    private static func retiredAfterFiftyTypedDictations() {
        let store = MemoryStore()
        for _ in 0..<49 { policy(store, at(0)).recordTypedDictation() }
        TestSupport.expect(policy(store, at(0)).shouldShow(), "49 typed dictations: still shown")
        policy(store, at(0)).recordTypedDictation()
        TestSupport.expectEqual(store.typedDictations, 50)
        TestSupport.expect(!policy(store, at(0)).shouldShow(), "Never again after 50")
    }

    private static func userDefaultsStore() {
        let defaults = UserDefaults(suiteName: "HoldTapHintTests-\(UUID().uuidString)")!
        let store = UserDefaultsHoldHintStore(defaults: defaults)
        TestSupport.expect(store.lastShown == nil && store.shownDay == nil, "Empty to begin with")
        let p = HoldHintPolicy(store: store, calendar: calendar, now: { at(0) })
        p.recordShown()
        p.recordTypedDictation()
        let again = UserDefaultsHoldHintStore(defaults: defaults)
        TestSupport.expectEqual(again.lastShown, at(0))
        TestSupport.expectEqual(again.shownOnDay, 1)
        TestSupport.expectEqual(again.typedDictations, 1)
        TestSupport.expectEqual(defaults.integer(forKey: "typed_dictation_count"), 1)
    }
}
