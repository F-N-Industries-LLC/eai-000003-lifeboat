import BrowserDriverKit
import Foundation
import SQLite3

public enum ArchiveStoreError: Error, Equatable, Sendable, CustomStringConvertible {
    case cannotOpen(String)
    case sqlite(String)
    /// Another process holds the archive (a second copy of Lifeboat, most likely). The file is sound.
    case busy(String)

    public var description: String {
        switch self {
        case .cannotOpen(let detail): return "The archive could not be opened. \(detail)"
        case .sqlite(let detail): return "The archive reported a problem. \(detail)"
        case .busy(let detail): return "The archive is in use by another copy of Lifeboat. \(detail)"
        }
    }
}

/// The archive on disk (F8 requirements 4 to 9): one SQLite file beside the data file, with an
/// FTS5 index over title and address. Every entry holds title, address, Space, browser, the time
/// it was closed and why.
///
/// Writes are durable before `add` returns (write-ahead log, full sync), because callers close a
/// tab only after its entry is in here.
public actor SQLiteArchive: ArchiveStore {
    public static let fileName = "archive.sqlite"

    /// How the full-text index finds words.
    public enum IndexKind: String, Sendable {
        /// Any part of a word matches ("hub" finds "github"). Needs SQLite 3.34 or later.
        case trigram
        /// The start of a word matches ("git" finds "github"). Used when trigrams are not available.
        case prefix
    }

    public nonisolated let url: URL
    public nonisolated let indexKind: IndexKind
    /// The name of the damaged archive file that was set aside when this one was opened, if any.
    public nonisolated let damagedCopy: String?
    private let connection: SQLiteConnection
    private var changes = 0

    /// Opens the archive in the Lifeboat data directory (default `~/Library/Application Support/Lifeboat/`).
    /// - Parameter busyTimeout: how long to wait, in seconds, for another process to let go of the file.
    public init(directory: URL? = nil, busyTimeout: TimeInterval = 2) throws {
        let folder = directory ?? Self.defaultDirectory
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw ArchiveStoreError.cannotOpen("The folder \(folder.path) could not be created.")
        }
        try self.init(url: folder.appendingPathComponent(Self.fileName), busyTimeout: busyTimeout)
    }

    /// Opens or creates the archive file at `url`. A file that is not a readable archive is kept
    /// aside as `archive.damaged-<time>.sqlite` and a new archive is started. An archive that
    /// another process is holding is sound, so it is left where it is and the error is thrown.
    public init(url: URL, busyTimeout: TimeInterval = 2) throws {
        self.url = url
        do {
            let opened = try Self.open(url, busyTimeout: busyTimeout)
            connection = opened.connection
            indexKind = opened.kind
            damagedCopy = nil
        } catch let error as ArchiveStoreError {
            if case .busy = error { throw error }
            guard FileManager.default.fileExists(atPath: url.path) else { throw error }
            let aside = url.deletingLastPathComponent()
                .appendingPathComponent("archive.damaged-\(Int(Date().timeIntervalSince1970)).sqlite")
            guard (try? FileManager.default.moveItem(at: url, to: aside)) != nil else { throw error }
            // The write-ahead log belongs to the file that was set aside and goes with it, so that
            // whatever can still be recovered from the pair stays recoverable.
            for suffix in ["-wal", "-shm"] where FileManager.default.fileExists(atPath: url.path + suffix) {
                if (try? FileManager.default.moveItem(atPath: url.path + suffix, toPath: aside.path + suffix)) == nil {
                    try? FileManager.default.removeItem(atPath: url.path + suffix)
                }
            }
            let opened = try Self.open(url, busyTimeout: busyTimeout)
            connection = opened.connection
            indexKind = opened.kind
            damagedCopy = aside.lastPathComponent
        }
    }

    /// What to tell the user when the archive had to be started afresh. Nil in normal running.
    public nonisolated var recoveryMessage: String? {
        damagedCopy.map {
            "Lifeboat's archive could not be read, so a new one was started. The old file was kept beside it as \($0)."
        }
    }

    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Lifeboat", isDirectory: true)
    }

    // MARK: Opening

    private static let schemaVersion: Int32 = 1

    private static func open(_ url: URL, busyTimeout: TimeInterval) throws -> (connection: SQLiteConnection, kind: IndexKind) {
        if !FileManager.default.fileExists(atPath: url.path) {
            // Only the user may read their browsing history.
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        let connection = try SQLiteConnection(path: url.path, busyTimeout: busyTimeout)
        try connection.execute("PRAGMA journal_mode = WAL")
        try connection.execute("PRAGMA synchronous = FULL")
        let version = try connection.scalarInt("PRAGMA user_version")
        guard version <= schemaVersion else {
            throw ArchiveStoreError.cannotOpen("It was written by a newer version of Lifeboat.")
        }
        if version == 0 {
            try connection.transaction {
                try connection.execute("""
                    CREATE TABLE IF NOT EXISTS archive(
                        seq INTEGER PRIMARY KEY AUTOINCREMENT,
                        id TEXT NOT NULL UNIQUE,
                        title TEXT NOT NULL,
                        url TEXT NOT NULL,
                        space_id TEXT,
                        space_name TEXT,
                        browser TEXT,
                        closed_at REAL NOT NULL,
                        reason TEXT NOT NULL,
                        extra TEXT
                    )
                    """)
                try connection.execute("CREATE INDEX IF NOT EXISTS archive_by_time ON archive(closed_at DESC, seq DESC)")
                try connection.execute("CREATE INDEX IF NOT EXISTS archive_by_space ON archive(space_id, closed_at DESC, seq DESC)")
                do {
                    try connection.execute("""
                        CREATE VIRTUAL TABLE IF NOT EXISTS archive_fts USING fts5(
                            title, url, content='archive', content_rowid='seq', tokenize='trigram')
                        """)
                } catch {
                    try connection.execute("""
                        CREATE VIRTUAL TABLE IF NOT EXISTS archive_fts USING fts5(
                            title, url, content='archive', content_rowid='seq',
                            tokenize='unicode61 remove_diacritics 2', prefix='1 2 3')
                        """)
                }
                try connection.execute("""
                    CREATE TRIGGER IF NOT EXISTS archive_after_insert AFTER INSERT ON archive BEGIN
                        INSERT INTO archive_fts(rowid, title, url) VALUES (new.seq, new.title, new.url);
                    END
                    """)
                try connection.execute("""
                    CREATE TRIGGER IF NOT EXISTS archive_after_delete AFTER DELETE ON archive BEGIN
                        INSERT INTO archive_fts(archive_fts, rowid, title, url) VALUES ('delete', old.seq, old.title, old.url);
                    END
                    """)
                try connection.execute("""
                    CREATE TRIGGER IF NOT EXISTS archive_after_update AFTER UPDATE ON archive BEGIN
                        INSERT INTO archive_fts(archive_fts, rowid, title, url) VALUES ('delete', old.seq, old.title, old.url);
                        INSERT INTO archive_fts(rowid, title, url) VALUES (new.seq, new.title, new.url);
                    END
                    """)
                try connection.execute("PRAGMA user_version = \(schemaVersion)")
            }
        }
        let definition = try connection.scalarText("SELECT sql FROM sqlite_master WHERE name = 'archive_fts'") ?? ""
        guard !definition.isEmpty else { throw ArchiveStoreError.cannotOpen("Its search index is missing.") }
        return (connection, definition.contains("trigram") ? .trigram : .prefix)
    }

    // MARK: ArchiveWriter

    private static let columns = "id, title, url, space_id, space_name, browser, closed_at, reason, extra"

    public func add(_ entries: [ArchiveEntry]) async throws {
        guard !entries.isEmpty else { return }
        var inserted = 0
        try connection.transaction {
            let statement = try connection.prepare(
                "INSERT OR IGNORE INTO archive(\(Self.columns)) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)")
            for entry in entries {
                statement.reset()
                statement.bind(1, entry.id)
                statement.bind(2, entry.title)
                statement.bind(3, entry.url)
                statement.bind(4, entry.spaceId)
                statement.bind(5, entry.spaceName)
                statement.bind(6, entry.browser?.rawValue)
                statement.bind(7, entry.closedAt.timeIntervalSince1970)
                statement.bind(8, entry.reason.rawValue)
                statement.bind(9, entry.extra.isEmpty
                    ? nil : String(decoding: JSONValue.object(entry.extra).serialized(pretty: false), as: UTF8.self))
                try statement.run()
                inserted += connection.changeCount
            }
        }
        if inserted > 0 { changes += 1 }
    }

    public func remove(ids: [String]) async throws {
        guard !ids.isEmpty else { return }
        var removed = 0
        try connection.transaction {
            let statement = try connection.prepare("DELETE FROM archive WHERE id = ?1")
            for id in ids {
                statement.reset()
                statement.bind(1, id)
                try statement.run()
                removed += connection.changeCount
            }
        }
        if removed > 0 { changes += 1 }
    }

    public func allEntries() async throws -> [ArchiveEntry] {
        try rows("SELECT \(Self.columns) FROM archive ORDER BY closed_at DESC, seq DESC", [])
    }

    // MARK: ArchiveStore

    public func search(_ query: ArchiveQuery) async throws -> [ArchiveEntry] {
        var (clause, values) = filter(for: query)
        values.append(.integer(Int64(max(0, query.limit))))
        values.append(.integer(Int64(max(0, query.offset))))
        return try rows("SELECT \(Self.columns) FROM archive\(clause) ORDER BY closed_at DESC, seq DESC LIMIT ? OFFSET ?", values)
    }

    public func count(_ query: ArchiveQuery) async throws -> Int {
        let (clause, values) = filter(for: query)
        let statement = try connection.prepare("SELECT COUNT(*) FROM archive\(clause)")
        statement.bind(values)
        return try statement.step() ? Int(statement.int(0)) : 0
    }

    public func entry(id: String) async throws -> ArchiveEntry? {
        try rows("SELECT \(Self.columns) FROM archive WHERE id = ?", [.text(id)]).first
    }

    public func facets() async throws -> [ArchiveSpaceFacet] {
        let statement = try connection.prepare("""
            SELECT a.space_id, COUNT(*),
                   (SELECT b.space_name FROM archive b WHERE b.space_id IS a.space_id AND b.space_name IS NOT NULL
                    ORDER BY b.closed_at DESC, b.seq DESC LIMIT 1)
            FROM archive a GROUP BY a.space_id ORDER BY COUNT(*) DESC, a.space_id
            """)
        var result: [ArchiveSpaceFacet] = []
        while try statement.step() {
            result.append(ArchiveSpaceFacet(spaceId: statement.text(0), spaceName: statement.text(2), count: Int(statement.int(1))))
        }
        return result
    }

    @discardableResult
    public func purge(closedBefore date: Date) async throws -> Int {
        let statement = try connection.prepare("DELETE FROM archive WHERE closed_at < ?1")
        statement.bind(1, date.timeIntervalSince1970)
        try statement.run()
        let removed = connection.changeCount
        if removed > 0 { changes += 1 }
        return removed
    }

    @discardableResult
    public func removeAll() async throws -> [ArchiveEntry] {
        var all: [ArchiveEntry] = []
        try connection.transaction {
            all = try rows("SELECT \(Self.columns) FROM archive ORDER BY closed_at DESC, seq DESC", [])
            try connection.execute("DELETE FROM archive")
        }
        if !all.isEmpty { changes += 1 }
        return all
    }

    public func revision() async -> Int { changes }

    /// How many entries the archive holds.
    public func totalCount() throws -> Int {
        Int(try connection.scalarInt("SELECT COUNT(*) FROM archive"))
    }

    // MARK: Queries

    /// The WHERE clause of a search. Words of three characters or more go to the full-text
    /// index; shorter ones cannot be indexed as trigrams and are matched directly.
    private func filter(for query: ArchiveQuery) -> (clause: String, values: [SQLiteValue]) {
        var conditions: [String] = []
        var values: [SQLiteValue] = []
        var indexed: [String] = []
        for term in query.terms {
            let quoted = "\"" + term.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            switch indexKind {
            case .trigram:
                if term.unicodeScalars.count >= 3 {
                    indexed.append(quoted)
                } else {
                    let pattern = "%" + Self.escapedForLike(term) + "%"
                    conditions.append("(title LIKE ? ESCAPE '\\' OR url LIKE ? ESCAPE '\\')")
                    values.append(.text(pattern))
                    values.append(.text(pattern))
                }
            case .prefix:
                indexed.append(quoted + "*")
            }
        }
        if !indexed.isEmpty {
            conditions.insert("seq IN (SELECT rowid FROM archive_fts WHERE archive_fts MATCH ?)", at: 0)
            values.insert(.text(indexed.joined(separator: " ")), at: 0)
        }
        switch query.space {
        case .all: break
        case .space(let id):
            conditions.append("space_id = ?")
            values.append(.text(id))
        case .noSpace:
            conditions.append("space_id IS NULL")
        }
        return (conditions.isEmpty ? "" : " WHERE " + conditions.joined(separator: " AND "), values)
    }

    private static func escapedForLike(_ text: String) -> String {
        var result = ""
        for character in text {
            if character == "\\" || character == "%" || character == "_" { result.append("\\") }
            result.append(character)
        }
        return result
    }

    private func rows(_ sql: String, _ values: [SQLiteValue]) throws -> [ArchiveEntry] {
        let statement = try connection.prepare(sql)
        statement.bind(values)
        var result: [ArchiveEntry] = []
        while try statement.step() {
            guard let id = statement.text(0), let title = statement.text(1), let url = statement.text(2),
                  let reason = statement.text(7).flatMap(ArchiveReason.init(rawValue:)) else { continue }
            var extra: JSONObject = [:]
            if let text = statement.text(8), let parsed = try? JSONValue.parse(Data(text.utf8)).objectValue { extra = parsed }
            result.append(ArchiveEntry(
                id: id, title: title, url: url, spaceId: statement.text(3), spaceName: statement.text(4),
                browser: statement.text(5).map { BrowserID($0) },
                closedAt: Date(timeIntervalSince1970: statement.double(6)), reason: reason, extra: extra))
        }
        return result
    }
}

// MARK: - SQLite plumbing

enum SQLiteValue: Sendable {
    case text(String)
    case integer(Int64)
    case real(Double)
    case null
}

/// One open database. Closed when the last reference goes. Used from one actor at a time.
final class SQLiteConnection: @unchecked Sendable {
    private let handle: OpaquePointer

    init(path: String, busyTimeout: TimeInterval = 2) throws {
        var opened: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let code = sqlite3_open_v2(path, &opened, flags, nil)
        guard code == SQLITE_OK, let opened else {
            let detail = opened.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite error \(code)"
            if let opened { sqlite3_close_v2(opened) }
            throw ArchiveStoreError.cannotOpen(detail)
        }
        handle = opened
        sqlite3_busy_timeout(handle, Int32(max(0, busyTimeout) * 1000))
    }

    deinit {
        sqlite3_close_v2(handle)
    }

    var changeCount: Int { Int(sqlite3_changes(handle)) }

    private var lastMessage: String { String(cString: sqlite3_errmsg(handle)) }

    /// The error for a call that just failed on `database` with `code`.
    static func failure(_ code: Int32, _ database: OpaquePointer) -> ArchiveStoreError {
        let message = String(cString: sqlite3_errmsg(database))
        switch code & 0xFF {
        case SQLITE_BUSY, SQLITE_LOCKED: return .busy(message)
        default: return .sqlite(message)
        }
    }

    func execute(_ sql: String) throws {
        let statement = try prepare(sql)
        while try statement.step() {}
    }

    func prepare(_ sql: String) throws -> SQLiteStatement {
        var statement: OpaquePointer?
        let code = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard code == SQLITE_OK, let statement else {
            if let statement { sqlite3_finalize(statement) }
            throw Self.failure(code, handle)
        }
        return SQLiteStatement(statement: statement, database: handle)
    }

    func scalarInt(_ sql: String) throws -> Int32 {
        let statement = try prepare(sql)
        return try statement.step() ? Int32(truncatingIfNeeded: statement.int(0)) : 0
    }

    func scalarText(_ sql: String) throws -> String? {
        let statement = try prepare(sql)
        return try statement.step() ? statement.text(0) : nil
    }

    /// Runs `body` as one change: all of it lands, or none of it.
    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}

final class SQLiteStatement {
    private let statement: OpaquePointer
    private let database: OpaquePointer
    /// Tells SQLite to copy a bound string, because Swift's buffer does not outlive the call.
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(statement: OpaquePointer, database: OpaquePointer) {
        self.statement = statement
        self.database = database
    }

    deinit {
        sqlite3_finalize(statement)
    }

    func reset() {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
    }

    func bind(_ index: Int32, _ value: String?) {
        if let value {
            sqlite3_bind_text(statement, index, value, -1, Self.transient)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    func bind(_ index: Int32, _ value: Double) {
        sqlite3_bind_double(statement, index, value)
    }

    func bind(_ values: [SQLiteValue]) {
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .text(let text): sqlite3_bind_text(statement, index, text, -1, Self.transient)
            case .integer(let number): sqlite3_bind_int64(statement, index, number)
            case .real(let number): sqlite3_bind_double(statement, index, number)
            case .null: sqlite3_bind_null(statement, index)
            }
        }
    }

    /// True when a row is ready to read, false when the statement is done.
    func step() throws -> Bool {
        let code = sqlite3_step(statement)
        switch code {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw SQLiteConnection.failure(code, database)
        }
    }

    func run() throws {
        while try step() {}
    }

    func text(_ column: Int32) -> String? {
        guard let pointer = sqlite3_column_text(statement, column) else { return nil }
        return String(cString: pointer)
    }

    func int(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
    func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
}
