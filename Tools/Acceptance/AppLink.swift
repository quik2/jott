import Foundation

/// One line of the acceptance app's event log.
struct AppEvent {
    let name: String
    let time: TimeInterval
    let fields: [String: Any]

    func string(_ key: String) -> String { fields[key] as? String ?? "" }
    func double(_ key: String) -> Double? { (fields[key] as? NSNumber)?.doubleValue }
}

/// The runner's side of the acceptance build's folder: the event log it
/// reads, the audio it substitutes, the commands it sends.
final class AppLink: @unchecked Sendable {
    let directory: URL
    private var nextCommand = 0
    private let lock = NSLock()

    init(directory: URL) {
        self.directory = directory
    }

    var eventsURL: URL { directory.appendingPathComponent("events.jsonl") }

    /// Empties the folder (the app recreates what it needs).
    func reset() {
        try? FileManager.default.removeItem(at: directory)
        for sub in ["", "cmd", "resp"] {
            try? FileManager.default.createDirectory(at: directory.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
    }

    // MARK: Events

    /// The log's current end; pass it to `events(since:)`.
    func mark() -> UInt64 {
        (try? FileManager.default.attributesOfItem(atPath: eventsURL.path)[.size] as? NSNumber)?.uint64Value ?? 0
    }

    func events(since offset: UInt64 = 0) -> [AppEvent] {
        guard let handle = try? FileHandle(forReadingFrom: eventsURL) else { return [] }
        defer { try? handle.close() }
        try? handle.seek(toOffset: offset)
        let data = (try? handle.readToEnd()) ?? Data()
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let name = object["event"] as? String,
                  let time = (object["t"] as? NSNumber)?.doubleValue else { return nil }
            return AppEvent(name: name, time: time, fields: object)
        }
    }

    /// Waits for the first event named `name` after `offset` that passes `where`.
    @discardableResult
    func waitFor(_ name: String, since offset: UInt64, timeout: TimeInterval,
                 where predicate: (AppEvent) -> Bool = { _ in true }) -> AppEvent? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let match = events(since: offset).first(where: { $0.name == name && predicate($0) }) { return match }
            Thread.sleep(forTimeInterval: 0.03)
        } while Date() < deadline
        return nil
    }

    // MARK: Audio

    /// From now on every finished recording is replaced by `fixture` (nil:
    /// the microphone's own audio is kept).
    func substitute(_ fixture: URL?) {
        let control = directory.appendingPathComponent("audio.path")
        if let fixture {
            try? fixture.path.write(to: control, atomically: true, encoding: .utf8)
        } else {
            try? FileManager.default.removeItem(at: control)
        }
    }

    // MARK: Commands

    struct CommandError: Error, CustomStringConvertible {
        let description: String
    }

    /// Sends one command and waits for its answer.
    @discardableResult
    func command(_ name: String, _ arguments: [String: Any] = [:], timeout: TimeInterval = 10) throws -> [String: Any] {
        lock.lock()
        nextCommand += 1
        let id = String(format: "%06d", nextCommand)
        lock.unlock()
        var body = arguments
        body["name"] = name
        let data = try JSONSerialization.data(withJSONObject: body)
        let temp = directory.appendingPathComponent("cmd/.\(id).tmp")
        try data.write(to: temp)
        try FileManager.default.moveItem(at: temp, to: directory.appendingPathComponent("cmd/\(id).json"))
        let reply = directory.appendingPathComponent("resp/\(id).json")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let data = try? Data(contentsOf: reply),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                try? FileManager.default.removeItem(at: reply)
                if let error = object["error"] as? String { throw CommandError(description: "\(name): \(error)") }
                return object
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        throw CommandError(description: "\(name): no answer within \(Int(timeout)) s")
    }

    func state() -> [String: Any] {
        (try? command("state")) ?? [:]
    }
}
