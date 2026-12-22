import Foundation
import SQLite3
import os
import Domain

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Serialised owner of the SQLite connection.
///
/// The connection handle never leaves this actor, which is what makes the
/// whole persistence layer free of data races without a single lock. Writes
/// that must land together are shipped in as a `[Statement]` batch and run
/// inside one transaction — there is deliberately no `async` escape hatch that
/// could interleave another task in the middle of a transaction.
public actor SQLiteDatabase {
    /// Owns the raw connection (and its prepared-statement cache) so both are
    /// released when the actor goes away. Unchecked `Sendable` is sound here
    /// because the box is private to the actor and its pointers are never read
    /// outside actor-isolated code.
    private final class ConnectionBox: @unchecked Sendable {
        var handle: OpaquePointer?
        var statements: [String: OpaquePointer] = [:]

        init(handle: OpaquePointer?) { self.handle = handle }

        func finalizeStatements() {
            for statement in statements.values { sqlite3_finalize(statement) }
            statements.removeAll()
        }

        func close() {
            finalizeStatements()
            if let handle { sqlite3_close_v2(handle) }
            handle = nil
        }

        deinit { close() }
    }

    /// Upper bound on cached prepared statements. Most SQL is static, but task
    /// queries are built dynamically, so the cache must not grow without limit.
    private static let statementCacheLimit = 64

    private let logger = Logger(subsystem: "com.daylok.app", category: "sqlite")
    private let box: ConnectionBox
    private var handle: OpaquePointer? { box.handle }
    public let path: String

    /// Opens (creating if needed) the database at `path` and applies the
    /// connection pragmas. Throws when the file is not a usable SQLite database
    /// or a required pragma does not take effect.
    public init(path: String) throws {
        try self.init(path: path, create: true)
    }

    /// - Parameter create: when `false`, a missing file is an error rather than
    ///   being created empty. Used to inspect backups.
    public init(path: String, create: Bool) throws {
        self.path = path
        var handle: OpaquePointer?
        var flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        if create { flags |= SQLITE_OPEN_CREATE }
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close_v2(handle)
            throw DomainError.persistence("Could not open database at \(path): \(message)")
        }
        do {
            try Self.configure(handle, path: path)
        } catch {
            sqlite3_close_v2(handle)
            throw error
        }
        self.box = ConnectionBox(handle: handle)
    }

    /// WAL keeps reads fast while a write is in flight; NORMAL sync is the
    /// right durability/speed trade-off for a local single-user app. Every
    /// pragma result is checked: a silently-ignored `foreign_keys` would turn
    /// every cascade in the schema into an orphan generator.
    private static func configure(_ handle: OpaquePointer, path: String) throws {
        func exec(_ sql: String) throws {
            var errorPointer: UnsafeMutablePointer<CChar>?
            if sqlite3_exec(handle, sql, nil, nil, &errorPointer) != SQLITE_OK {
                let message = errorPointer.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(handle))
                sqlite3_free(errorPointer)
                throw DomainError.persistence("\(message) — while configuring \(path): \(sql)")
            }
        }
        func pragmaText(_ sql: String) throws -> String? {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw DomainError.persistence("\(String(cString: sqlite3_errmsg(handle))) — while configuring \(path)")
            }
            defer { sqlite3_finalize(statement) }
            let step = sqlite3_step(statement)
            guard step == SQLITE_ROW || step == SQLITE_DONE else {
                throw DomainError.persistence("\(String(cString: sqlite3_errmsg(handle))) — while configuring \(path)")
            }
            guard step == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else { return nil }
            return String(cString: text)
        }

        try exec("PRAGMA busy_timeout = 3000;")
        let journalMode = try pragmaText("PRAGMA journal_mode = WAL;")?.lowercased()
        // In-memory databases report "memory"; anything else means the file
        // could not be switched to WAL (e.g. read-only media).
        let isMemory = path == ":memory:" || path.isEmpty
        guard journalMode == "wal" || (isMemory && journalMode == "memory") else {
            throw DomainError.persistence("Could not enable WAL journaling (got \(journalMode ?? "nothing")).")
        }
        try exec("PRAGMA synchronous = NORMAL;")
        try exec("PRAGMA foreign_keys = ON;")
        guard try pragmaText("PRAGMA foreign_keys;") == "1" else {
            throw DomainError.persistence("Could not enable foreign key enforcement.")
        }
        try exec("PRAGMA temp_store = MEMORY;")
    }

    public func close() {
        box.close()
    }

    // MARK: - Execution

    @discardableResult
    public func execute(_ sql: String, _ parameters: [SQLValue] = []) throws -> Int {
        try run(sql, parameters)
        return Int(sqlite3_changes(handle))
    }

    /// Runs every statement inside a single transaction, rolling back entirely
    /// on the first failure. This is how all multi-table writes are persisted.
    public func executeBatch(_ statements: [Statement]) throws {
        guard !statements.isEmpty else { return }
        try transaction {
            for statement in statements {
                try run(statement.sql, statement.parameters)
            }
        }
    }

    /// Executes a multi-statement script outside any transaction management.
    /// Prefer `executeBatch` for data and `applyMigration` for schema changes.
    public func executeScript(_ sql: String) throws {
        guard let handle else { throw DomainError.persistence("Database is closed.") }
        var errorPointer: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(handle, sql, nil, nil, &errorPointer) != SQLITE_OK {
            let message = errorPointer.map { String(cString: $0) } ?? "unknown error"
            sqlite3_free(errorPointer)
            throw DomainError.persistence(message)
        }
    }

    /// Applies a schema script and bumps `user_version` in the *same*
    /// transaction, so a crash or a failing statement leaves the schema and its
    /// version exactly as they were.
    public func applyMigration(version: Int, script: String) throws {
        try transaction {
            try executeScript(script)
            try executeScript("PRAGMA user_version = \(version);")
        }
        // The schema changed: cached statements may refer to old tables.
        box.finalizeStatements()
    }

    public func query(_ sql: String, _ parameters: [SQLValue] = []) throws -> [Row] {
        let statement = try prepared(sql)
        defer { reset(statement) }
        try bind(parameters, to: statement)

        let columnCount = Int(sqlite3_column_count(statement))
        var names: [String] = []
        names.reserveCapacity(columnCount)
        for index in 0..<columnCount {
            names.append(String(cString: sqlite3_column_name(statement, Int32(index))))
        }

        var rows: [Row] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else {
                throw DomainError.persistence("\(lastErrorMessage) — while stepping: \(sql)")
            }
            var values: [SQLValue] = []
            values.reserveCapacity(columnCount)
            for index in 0..<columnCount {
                values.append(value(of: statement, at: Int32(index)))
            }
            rows.append(Row(columns: names, values: values))
        }
        return rows
    }

    /// The first column of the first row as an integer (0 when there is none).
    /// Addressed by position, so `SELECT COUNT(*) FROM …` works without an alias.
    public func scalarInt(_ sql: String, _ parameters: [SQLValue] = []) throws -> Int {
        let rows = try query(sql, parameters)
        switch rows.first?[index: 0] {
        case let .integer(value): return Int(value)
        case let .real(value): return Int(value)
        default: return 0
        }
    }

    // MARK: - Schema version

    public func userVersion() throws -> Int {
        try scalarInt("PRAGMA user_version;")
    }

    public func setUserVersion(_ version: Int) throws {
        try executeScript("PRAGMA user_version = \(version);")
    }

    /// Flushes the write-ahead log into the main file.
    public func checkpoint() throws {
        try executeScript("PRAGMA wal_checkpoint(TRUNCATE);")
    }

    public func integrityCheck() throws -> Bool {
        let rows = try query("PRAGMA integrity_check;")
        return rows.count == 1 && rows.first?[index: 0] == .text("ok")
    }

    public func vacuum() throws {
        try executeScript("VACUUM;")
    }

    // MARK: - Backup / restore

    /// Writes a consistent, compacted snapshot to `path` with `VACUUM INTO`.
    /// The snapshot is taken inside one read transaction, so it can never be
    /// torn by a concurrent checkpoint. `path` must not exist yet.
    public func snapshot(to path: String) throws {
        try run("VACUUM INTO ?;", [.text(path)])
    }

    /// Replaces this database's contents with the database at `sourcePath`
    /// using SQLite's online-backup API. The copy happens inside a write
    /// transaction on this connection: if it fails, nothing changes. The
    /// connection stays open, so every store keeps working afterwards.
    public func replaceContents(withDatabaseAt sourcePath: String) throws {
        guard let handle else { throw DomainError.persistence("Database is closed.") }
        var source: OpaquePointer?
        // Read-write (never create) so a WAL-mode source can set up its shared
        // memory; the source is only read.
        guard sqlite3_open_v2(sourcePath, &source, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let source else {
            let message = source.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close_v2(source)
            throw DomainError.persistence("Could not open backup: \(message)")
        }
        defer { sqlite3_close_v2(source) }

        box.finalizeStatements()
        guard let backup = sqlite3_backup_init(handle, "main", source, "main") else {
            throw DomainError.persistence("Could not start restore: \(lastErrorMessage)")
        }
        let step = sqlite3_backup_step(backup, -1)
        let finish = sqlite3_backup_finish(backup)
        guard step == SQLITE_DONE, finish == SQLITE_OK else {
            throw DomainError.persistence("Restore failed: \(String(cString: sqlite3_errstr(step == SQLITE_DONE ? finish : step)))")
        }
        logger.info("Database contents replaced from backup")
    }

    // MARK: - Internals

    /// `BEGIN IMMEDIATE` … `COMMIT`, with `ROLLBACK` on any error so the
    /// connection is never left inside an open transaction.
    private func transaction(_ body: () throws -> Void) throws {
        try run("BEGIN IMMEDIATE;", [])
        do {
            try body()
            try run("COMMIT;", [])
        } catch {
            if let handle, sqlite3_get_autocommit(handle) == 0 {
                try? run("ROLLBACK;", [])
            }
            logger.error("Transaction rolled back: \(String(describing: error), privacy: .public)")
            throw error
        }
    }

    private func run(_ sql: String, _ parameters: [SQLValue]) throws {
        let statement = try prepared(sql)
        defer { reset(statement) }
        try bind(parameters, to: statement)
        let result = sqlite3_step(statement)
        guard result == SQLITE_DONE || result == SQLITE_ROW else {
            throw DomainError.persistence("\(lastErrorMessage) — while executing: \(sql)")
        }
    }

    /// Returns a cached prepared statement for `sql`, preparing it on first use.
    private func prepared(_ sql: String) throws -> OpaquePointer {
        guard let handle else { throw DomainError.persistence("Database is closed.") }
        if let cached = box.statements[sql] { return cached }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v3(handle, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &statement, nil) == SQLITE_OK,
              let statement
        else {
            throw DomainError.persistence("\(lastErrorMessage) — while preparing: \(sql)")
        }
        if box.statements.count >= Self.statementCacheLimit {
            box.finalizeStatements()
        }
        box.statements[sql] = statement
        return statement
    }

    private func reset(_ statement: OpaquePointer) {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
    }

    private func bind(_ parameters: [SQLValue], to statement: OpaquePointer) throws {
        let expected = Int(sqlite3_bind_parameter_count(statement))
        guard expected == parameters.count else {
            throw DomainError.persistence("Expected \(expected) parameter(s), got \(parameters.count).")
        }
        for (offset, parameter) in parameters.enumerated() {
            let index = Int32(offset + 1)
            let status: Int32
            switch parameter {
            case .null:
                status = sqlite3_bind_null(statement, index)
            case let .integer(value):
                status = sqlite3_bind_int64(statement, index, value)
            case let .real(value):
                status = sqlite3_bind_double(statement, index, value)
            case let .text(value):
                status = sqlite3_bind_text(statement, index, value, -1, sqliteTransient)
            }
            guard status == SQLITE_OK else {
                throw DomainError.persistence("Failed to bind parameter \(index): \(lastErrorMessage)")
            }
        }
    }

    private func value(of statement: OpaquePointer, at index: Int32) -> SQLValue {
        switch sqlite3_column_type(statement, index) {
        case SQLITE_INTEGER: .integer(sqlite3_column_int64(statement, index))
        case SQLITE_FLOAT: .real(sqlite3_column_double(statement, index))
        case SQLITE_TEXT: .text(String(cString: sqlite3_column_text(statement, index)))
        default: .null
        }
    }

    private var lastErrorMessage: String {
        guard let handle else { return "database closed" }
        return String(cString: sqlite3_errmsg(handle))
    }
}
