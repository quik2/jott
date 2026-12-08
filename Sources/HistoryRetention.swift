import Foundation

/// How long dictation history (rows in PipelineHistory.sqlite and their audio
/// files) is kept. Applied at launch and once an hour.
enum HistoryRetention: String, CaseIterable, Identifiable {
    case oneDay = "1d"
    case sevenDays = "7d"
    case thirtyDays = "30d"
    case forever

    static let storageKey = "history_retention"
    static let defaultValue: HistoryRetention = .sevenDays
    static let sweepInterval: TimeInterval = 60 * 60

    var id: String { rawValue }

    var title: String {
        switch self {
        case .oneDay: return "1 day"
        case .sevenDays: return "7 days"
        case .thirtyDays: return "30 days"
        case .forever: return "Forever"
        }
    }

    var maxAge: TimeInterval? {
        switch self {
        case .oneDay: return 24 * 60 * 60
        case .sevenDays: return 7 * 24 * 60 * 60
        case .thirtyDays: return 30 * 24 * 60 * 60
        case .forever: return nil
        }
    }

    /// Entries strictly older than this date are deleted; nil keeps everything.
    func cutoffDate(now: Date) -> Date? {
        maxAge.map { now.addingTimeInterval(-$0) }
    }

    static func load(from defaults: UserDefaults) -> HistoryRetention {
        defaults.string(forKey: storageKey).flatMap(HistoryRetention.init(rawValue:)) ?? defaultValue
    }

    func save(to defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.storageKey)
    }
}

/// Which history rows keep their recording. Rows themselves live until
/// `HistoryRetention` removes them; recordings are the heavy part (about
/// 32 KB a second), so only the newest `keepNewest` rows keep theirs, plus
/// any row that can still be retried (it has no text, and Retry needs the
/// audio). Every other row's recording is deleted and the row forgets it.
enum HistoryAudioPolicy {
    static let keepNewest = 20

    /// The rows whose recordings should go now. `items` in any order; only
    /// rows that still have a recording matter, so AppState passes just
    /// those (`PipelineHistoryStore.loadHistoryWithAudio`): rows that lost
    /// theirs are always older than every row that kept one.
    static func rowsReleasingAudio(_ items: [PipelineHistoryItem], keepNewest: Int = keepNewest) -> [PipelineHistoryItem] {
        let newestFirst = items.sorted { $0.timestamp > $1.timestamp }
        return newestFirst.dropFirst(max(0, keepNewest)).filter { item in
            guard item.audioFileName != nil else { return false }
            let retryable = JotHistoryMapping.entry(from: item).map { $0.status != .normal } ?? false
            return !retryable
        }
    }
}
