import Foundation
import SQLite3

/// Reading the user's sent messages from Messages' own database,
/// `~/Library/Messages/chat.db`, for "Your texting style". Only after the
/// user clicks "Learn my texting style", only that one file, read-only, and
/// only rows the user sent (`is_from_me = 1`): a received message's text is
/// never read. macOS protects the folder with Full Disk Access, which Jott
/// does not ask for; the user grants it in System Settings.
///
/// The live file, not a copy: Messages keeps the database in WAL mode, so
/// recent messages may still be in `chat.db-wal`. Opened read-only with
/// SQLite's own locking (`file:…?mode=ro`), a reader gets one consistent
/// snapshot including the WAL, never writes anything, and does not hold up
/// Messages (WAL readers do not block the writer). `immutable=1` would be
/// wrong for a live file: it tells SQLite the file cannot change, so it
/// ignores the WAL (missing recent messages) and takes no locks (a write
/// in the middle of the read can look like corruption). Copying the file
/// and its WAL is not atomic either: the two copies can come from
/// different moments. The copy is kept only as a fallback for a database
/// SQLite cannot open read-only in place (no shared-memory file to join).
///
/// The test runner compiles this file and runs it against a synthetic database.
enum MessagesDatabase {
    enum Access: Equatable, Sendable {
        case readable
        /// macOS refused: Jott does not have Full Disk Access.
        case noPermission
        /// No Messages database on this Mac.
        case missing
        case failed(Int32)
    }

    enum ReadError: Error, Equatable {
        case cannotOpen(Int32)
        /// Not a database with Messages' `message` table and the columns Jott reads.
        case notMessages
        case query(Int32)
    }

    struct ReadResult: Sendable {
        /// Newest first.
        var messages: [SentMessage]
        /// Sent rows looked at, kept or not.
        var rowsRead: Int
        var skipped: [SentMessageFilter.Skip: Int]
    }

    /// At most this many messages are kept, the most recent.
    static let maxMessages = 20_000
    /// And at most this many sent rows are looked at to find them.
    static let maxRowsRead = 100_000

    static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages/chat.db")
    }

    /// Whether the file can be opened: the one way to know if Jott has Full
    /// Disk Access (there is no API to ask). Opens and closes it; reads nothing.
    static func access(_ url: URL = defaultURL) -> Access {
        let fd = open(url.path, O_RDONLY)
        if fd >= 0 {
            close(fd)
            return .readable
        }
        switch errno {
        case EPERM, EACCES: return .noPermission
        case ENOENT, ENOTDIR: return .missing
        default: return .failed(errno)
        }
    }

    /// The user's sent messages, newest first, filtered by
    /// `SentMessageFilter`. `progress` is called now and then with the rows read so far.
    static func readSentMessages(at url: URL = defaultURL, limit: Int = maxMessages,
                                 progress: ((Int) -> Void)? = nil) throws -> ReadResult {
        do {
            let db = try openReadOnly(uri: liveURI(url))
            defer { sqlite3_close_v2(db) }
            return try read(db, limit: limit, progress: progress)
        } catch ReadError.cannotOpen(let code) where isLockingProblem(code) {
            return try readCopy(of: url, limit: limit, progress: progress)
        } catch ReadError.query(let code) where isLockingProblem(code) {
            return try readCopy(of: url, limit: limit, progress: progress)
        }
    }

    static func liveURI(_ url: URL) -> String {
        var components = URLComponents()
        components.scheme = "file"
        components.path = url.path
        components.queryItems = [URLQueryItem(name: "mode", value: "ro")]
        return components.string ?? "file:\(url.path)?mode=ro"
    }

    // MARK: - Private

    private static func isLockingProblem(_ code: Int32) -> Bool {
        [SQLITE_CANTOPEN, SQLITE_READONLY, SQLITE_BUSY, SQLITE_LOCKED, SQLITE_PROTOCOL].contains(code & 0xFF)
    }

    private static func openReadOnly(uri: String) throws -> OpaquePointer {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        let status = sqlite3_open_v2(uri, &db, flags, nil)
        guard status == SQLITE_OK, let db else {
            if let db { sqlite3_close_v2(db) }
            throw ReadError.cannotOpen(status)
        }
        sqlite3_busy_timeout(db, 2_000)
        sqlite3_exec(db, "PRAGMA query_only = 1", nil, nil, nil)
        return db
    }

    /// The fallback: the database and its WAL copied into a private
    /// temporary folder (0700), read there, and deleted.
    private static func readCopy(of url: URL, limit: Int, progress: ((Int) -> Void)?) throws -> ReadResult {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent("jot-style-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: folder) }
        let copy = folder.appendingPathComponent("chat.db")
        try manager.copyItem(at: url, to: copy)
        let wal = URL(fileURLWithPath: url.path + "-wal")
        if manager.fileExists(atPath: wal.path) {
            try manager.copyItem(at: wal, to: URL(fileURLWithPath: copy.path + "-wal"))
        }
        var db: OpaquePointer?
        let status = sqlite3_open_v2(copy.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX, nil)
        guard status == SQLITE_OK, let db else {
            if let db { sqlite3_close_v2(db) }
            throw ReadError.cannotOpen(status)
        }
        defer { sqlite3_close_v2(db) }
        return try read(db, limit: limit, progress: progress)
    }

    private static func columns(of table: String, in db: OpaquePointer) -> Set<String> {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table))", -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        var names: Set<String> = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let name = sqlite3_column_text(statement, 1) { names.insert(String(cString: name)) }
        }
        return names
    }

    private static func read(_ db: OpaquePointer, limit: Int, progress: ((Int) -> Void)?) throws -> ReadResult {
        let messageColumns = columns(of: "message", in: db)
        guard ["text", "attributedBody", "date", "is_from_me"].allSatisfy(messageColumns.contains) else {
            // A database SQLite could not read at all also lands here; tell them apart.
            var check: OpaquePointer?
            let status = sqlite3_prepare_v2(db, "SELECT 1 FROM sqlite_master LIMIT 1", -1, &check, nil)
            sqlite3_finalize(check)
            if status != SQLITE_OK { throw ReadError.query(status) }
            throw ReadError.notMessages
        }
        func optional(_ column: String, _ fallback: String) -> String {
            messageColumns.contains(column) ? "m.\(column)" : fallback
        }
        let conversation = columns(of: "chat_message_join", in: db).isSuperset(of: ["chat_id", "message_id"])
            ? "(SELECT cmj.chat_id FROM chat_message_join cmj WHERE cmj.message_id = m.ROWID LIMIT 1)" : "NULL"
        // Only the user's own messages: the WHERE clause is the guarantee
        // that no received message's text is ever read.
        let sql = """
            SELECT m.text, m.attributedBody, m.date,
                   \(optional("associated_message_type", "0")), \(optional("cache_has_attachments", "0")),
                   \(optional("item_type", "0")), \(optional("balloon_bundle_id", "NULL")),
                   \(optional("is_audio_message", "0")), \(optional("date_retracted", "0")), \(conversation)
            FROM message m
            WHERE m.is_from_me = 1
            ORDER BY m.date DESC, m.ROWID DESC
            """
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard prepared == SQLITE_OK, let statement else { throw ReadError.query(prepared) }
        defer { sqlite3_finalize(statement) }

        var result = ReadResult(messages: [], rowsRead: 0, skipped: [:])
        while result.messages.count < limit, result.rowsRead < maxRowsRead {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw ReadError.query(step) }
            result.rowsRead += 1
            if result.rowsRead % 2_000 == 0 { progress?(result.rowsRead) }

            var text = string(statement, 0)
            if text.map(SentMessageFilter.cleaned)?.isEmpty ?? true, let blob = data(statement, 1) {
                text = AttributedBodyDecoder.text(from: blob) ?? text
            }
            let row = SentMessageFilter.Row(
                text: text,
                associatedType: Int(sqlite3_column_int64(statement, 3)),
                hasAttachments: sqlite3_column_int64(statement, 4) != 0,
                itemType: Int(sqlite3_column_int64(statement, 5)),
                balloonBundleID: string(statement, 6),
                isAudio: sqlite3_column_int64(statement, 7) != 0,
                isRetracted: sqlite3_column_int64(statement, 8) != 0)
            switch SentMessageFilter.evaluate(row) {
            case .success(let kept):
                let conversation = sqlite3_column_type(statement, 9) == SQLITE_NULL ? nil : sqlite3_column_int64(statement, 9)
                result.messages.append(SentMessage(text: kept, date: date(sqlite3_column_int64(statement, 2)),
                                                   conversation: conversation))
            case .failure(let reason):
                result.skipped[reason, default: 0] += 1
            }
        }
        return result
    }

    private static func string(_ statement: OpaquePointer, _ column: Int32) -> String? {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL, let bytes = sqlite3_column_text(statement, column) else {
            return nil
        }
        let count = Int(sqlite3_column_bytes(statement, column))
        return String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
    }

    private static func data(_ statement: OpaquePointer, _ column: Int32) -> Data? {
        guard sqlite3_column_type(statement, column) == SQLITE_BLOB, let bytes = sqlite3_column_blob(statement, column) else {
            return nil
        }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
    }

    /// Messages' dates count from 2001-01-01: nanoseconds since macOS
    /// 10.13, seconds before.
    static func date(_ raw: Int64) -> Date {
        let seconds = abs(raw) > 100_000_000_000 ? Double(raw) / 1_000_000_000 : Double(raw)
        return Date(timeIntervalSinceReferenceDate: seconds)
    }
}
