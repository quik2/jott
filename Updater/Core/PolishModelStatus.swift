import Foundation

/// `~/Library/Application Support/<App>/Models/status.json`, written by
/// `JotUpdater fetch-model` while it runs (atomically, about twice a second
/// while bytes arrive) and when it ends. The app polls it to show progress;
/// it never needs the network to do so. Compiled into both the helper and
/// the app, so both read and write it with this one type. No URLs or hosts.
///
/// ```json
/// { "bytesDone": 1048576, "bytesTotal": 4650485632, "model": "gemma-4-e4b",
///   "state": "downloading", "updatedAt": "2026-12-07T10:00:00Z" }
/// ```
///
/// The files on disk are the truth: a model is installed when
/// `PolishModel.isInstalled(in:)` says so, whatever this file says.
struct PolishModelStatus: Codable, Equatable {
    enum State: String, Codable, CaseIterable {
        /// Bytes are arriving; `bytesDone` grows.
        case downloading
        /// A file is complete and its SHA-256 is being checked.
        case verifying
        /// Every file is in place and verified.
        case ready
        /// The fetch stopped; `reason` says why. Partial files are kept for
        /// a later resume unless they were wrong (`checksum`).
        case failed
        /// The app stopped the fetch (SIGTERM). Partial files are kept.
        case cancelled
    }

    enum Reason: String, Codable, CaseIterable {
        /// The connection failed, timed out or was interrupted. Retrying resumes.
        case network
        /// Not enough free space; `bytesNeeded` says how much the fetch needs.
        case notEnoughSpace = "not-enough-space"
        /// A finished file was not the catalogued size or SHA-256. It was deleted.
        case checksum
        /// The server answered something the helper does not accept.
        case server
        /// Another fetch holds `Models/.lock`. The helper prints this and
        /// exits 1 without writing the file, which belongs to the running fetch.
        case busy
        /// The name is not in `PolishModelCatalog`.
        case unknownModel = "unknown-model"
    }

    var model: String
    var state: State
    /// Bytes of the whole model (all files) on disk, verified or not.
    var bytesDone: Int64
    var bytesTotal: Int64
    var reason: Reason?
    /// For `not-enough-space`: the free space the fetch needs, in bytes (the
    /// bytes still to download plus `PolishModelFetchPlan.spaceReserve`), not the
    /// shortfall.
    var bytesNeeded: Int64?
    var updatedAt: Date

    /// While a fetch runs, the helper rewrites the file at least every time
    /// bytes arrive (throttled to about 0.5 s) and while it hashes. Longer
    /// silence than this means the helper is gone (killed, or the Mac slept).
    static let staleAfter: TimeInterval = 120

    /// 0...1 of the whole model.
    var fraction: Double {
        guard bytesTotal > 0 else { return state == .ready ? 1 : 0 }
        return min(1, max(0, Double(bytesDone) / Double(bytesTotal)))
    }

    /// True while a fetch says it is running.
    var isRunning: Bool { state == .downloading || state == .verifying }

    /// A running state that has not been rewritten for `staleAfter`: the
    /// helper that wrote it is no longer running. Finished states never go stale.
    func isStale(now: Date = Date()) -> Bool {
        isRunning && now.timeIntervalSince(updatedAt) > Self.staleAfter
    }

    func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(Self.formatter.string(from: date))
        }
        // Plain strings and integers only.
        return (try! encoder.encode(self)) + Data("\n".utf8)
    }

    /// Reads a status file. Too large, not JSON, or missing a field: nil. An
    /// unknown reason is dropped rather than failing the whole file.
    static func decode(_ data: Data) -> PolishModelStatus? {
        guard data.count <= 16 << 10 else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            guard let date = formatter.date(from: text) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not a date"))
            }
            return date
        }
        guard let status = try? decoder.decode(PolishModelStatus.self, from: data),
              (1...128).contains(status.model.utf8.count), status.bytesDone >= 0, status.bytesTotal >= 0 else { return nil }
        return status
    }

    init(model: String, state: State, bytesDone: Int64, bytesTotal: Int64, reason: Reason? = nil,
         bytesNeeded: Int64? = nil, updatedAt: Date = Date()) {
        self.model = model
        self.state = state
        self.bytesDone = bytesDone
        self.bytesTotal = bytesTotal
        self.reason = reason
        self.bytesNeeded = bytesNeeded
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case model, state, bytesDone, bytesTotal, reason, bytesNeeded, updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        model = try c.decode(String.self, forKey: .model)
        state = try c.decode(State.self, forKey: .state)
        bytesDone = try c.decode(Int64.self, forKey: .bytesDone)
        bytesTotal = try c.decode(Int64.self, forKey: .bytesTotal)
        reason = try? c.decodeIfPresent(Reason.self, forKey: .reason)
        bytesNeeded = try? c.decodeIfPresent(Int64.self, forKey: .bytesNeeded)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }

    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}
