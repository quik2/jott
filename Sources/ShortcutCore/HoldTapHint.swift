import Foundation

/// A press of the hold key so short it cannot be a dictation: treated as a
/// tap (nothing recorded, no history, no error) and answered, now and then,
/// with the hint "Hold {key} and think out loud, then let go."
enum HoldTap {
    static let maximumSeconds: TimeInterval = 0.3

    /// `wasChord`: another key or modifier went down while the hold key was
    /// down (fn + an arrow, fn + Command ...), so it was a shortcut, not a tap.
    /// The Space latch never reaches here: it switches to hands-free first.
    static func isTap(heldFor seconds: TimeInterval, wasChord: Bool) -> Bool {
        !wasChord && seconds >= 0 && seconds < maximumSeconds
    }
}

/// Where the hint's rate limit lives. `UserDefaultsHoldHintStore` in the app,
/// an in-memory one in tests.
protocol HoldHintStoring: AnyObject {
    var lastShown: Date? { get set }
    /// The calendar day `shownOnDay` counts, as "yyyy-mm-dd".
    var shownDay: String? { get set }
    var shownOnDay: Int { get set }
    /// Dictations typed into an app (a delivered paste), counted for good.
    var typedDictations: Int { get set }
}

/// At most twice per calendar day, never within a minute of the last one, and
/// never again once 50 dictations have been typed: by then the gesture is learnt.
struct HoldHintPolicy {
    static let maximumPerDay = 2
    static let minimumGap: TimeInterval = 60
    static let retireAfterTypedDictations = 50

    let store: HoldHintStoring
    var calendar: Calendar = .current
    var now: () -> Date = Date.init

    func shouldShow() -> Bool {
        let now = now()
        if store.typedDictations >= Self.retireAfterTypedDictations { return false }
        if let last = store.lastShown, now.timeIntervalSince(last) < Self.minimumGap { return false }
        let shownToday = store.shownDay == dayKey(now) ? store.shownOnDay : 0
        return shownToday < Self.maximumPerDay
    }

    func recordShown() {
        let now = now()
        let today = dayKey(now)
        store.shownOnDay = store.shownDay == today ? store.shownOnDay + 1 : 1
        store.shownDay = today
        store.lastShown = now
    }

    func recordTypedDictation() {
        guard store.typedDictations < Int.max else { return }
        store.typedDictations += 1
    }

    private func dayKey(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

/// The app's store: four keys of their own in UserDefaults.
final class UserDefaultsHoldHintStore: HoldHintStoring {
    private let defaults: UserDefaults
    private enum Key {
        static let lastShown = "hold_hint_last_shown"
        static let shownDay = "hold_hint_shown_day"
        static let shownOnDay = "hold_hint_shown_on_day"
        static let typedDictations = "typed_dictation_count"
    }

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var lastShown: Date? {
        get { defaults.object(forKey: Key.lastShown) as? Date }
        set { defaults.set(newValue, forKey: Key.lastShown) }
    }
    var shownDay: String? {
        get { defaults.string(forKey: Key.shownDay) }
        set { defaults.set(newValue, forKey: Key.shownDay) }
    }
    var shownOnDay: Int {
        get { defaults.integer(forKey: Key.shownOnDay) }
        set { defaults.set(newValue, forKey: Key.shownOnDay) }
    }
    var typedDictations: Int {
        get { defaults.integer(forKey: Key.typedDictations) }
        set { defaults.set(newValue, forKey: Key.typedDictations) }
    }
}
