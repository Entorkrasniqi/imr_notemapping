import Foundation
import SQLite3

/// A value bound to a `?` placeholder.
enum DBValue {
    case null
    case int(Int64)
    case double(Double)
    case text(String)

    static func integer(_ value: Int) -> DBValue { .int(Int64(value)) }
    static func optionalText(_ value: String?) -> DBValue { value.map { DBValue.text($0) } ?? .null }
    static func optionalDouble(_ value: Double?) -> DBValue { value.map { DBValue.double($0) } ?? .null }
}

struct SQLiteError: LocalizedError {
    let code: Int32
    let message: String
    let sql: String

    var errorDescription: String? { "Database error \(code): \(message)" }
}

/// One result row, valid only inside the `query` callback.
struct DBRow {
    fileprivate let statement: OpaquePointer

    func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }
    func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
    func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }

    func text(_ column: Int32) -> String? {
        guard let bytes = sqlite3_column_text(statement, column) else { return nil }
        return String(cString: bytes)
    }
}

/// A deliberately thin wrapper over the SQLite that ships with macOS — the
/// same "no dependencies" choice the rest of the app makes. It is **not**
/// thread-safe on its own: `LibraryStore` owns the only instance and is an
/// actor, which serializes every call.
final class SQLiteDatabase {
    private var handle: OpaquePointer?

    init(path: String) throws {
        var opened: OpaquePointer?
        let result = sqlite3_open_v2(path, &opened, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard result == SQLITE_OK, let opened else {
            let message = opened.map { String(cString: sqlite3_errmsg($0)) } ?? "out of memory"
            sqlite3_close(opened)
            throw SQLiteError(code: result, message: message, sql: "open \(path)")
        }
        handle = opened
        sqlite3_busy_timeout(opened, 5_000)
        // Off by default in SQLite; the schema's ON DELETE CASCADEs need it.
        try execute("PRAGMA foreign_keys = ON")
        // WAL keeps a crash mid-write from corrupting the file and lets a
        // backup read while the app writes. FULL syncs every commit: notes
        // change a few times a second at most, so durability costs nothing.
        try execute("PRAGMA journal_mode = WAL")
        try execute("PRAGMA synchronous = FULL")
    }

    deinit {
        sqlite3_close_v2(handle)
    }

    // MARK: - Statements

    func execute(_ sql: String, _ parameters: [DBValue] = []) throws {
        let statement = try prepare(sql, parameters)
        defer { sqlite3_finalize(statement) }
        var result = sqlite3_step(statement)
        // PRAGMAs such as journal_mode answer with a row; discard it.
        while result == SQLITE_ROW { result = sqlite3_step(statement) }
        guard result == SQLITE_DONE else { throw failure(result, sql) }
    }

    /// Runs several `;`-separated statements (schema scripts).
    func executeScript(_ script: String) throws {
        let result = sqlite3_exec(handle, script, nil, nil, nil)
        guard result == SQLITE_OK else { throw failure(result, script) }
    }

    func query<T>(_ sql: String, _ parameters: [DBValue] = [], _ map: (DBRow) throws -> T) throws -> [T] {
        let statement = try prepare(sql, parameters)
        defer { sqlite3_finalize(statement) }
        var rows: [T] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_ROW {
                rows.append(try map(DBRow(statement: statement)))
            } else if result == SQLITE_DONE {
                return rows
            } else {
                throw failure(result, sql)
            }
        }
    }

    /// All-or-nothing: either every statement in `body` is committed or
    /// none is. `IMMEDIATE` takes the write lock up front, so a second
    /// writer waits instead of failing halfway through.
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let value = try body()
            try execute("COMMIT")
            return value
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    var userVersion: Int {
        get throws { try query("PRAGMA user_version") { $0.int(0) }.first ?? 0 }
    }

    func setUserVersion(_ version: Int) throws {
        // PRAGMA arguments can't be bound; `version` is an Int, not user text.
        try execute("PRAGMA user_version = \(version)")
    }

    /// A consistent copy of the whole database in one new file, safe while
    /// the app is running.
    func copy(to destination: URL) throws {
        let escaped = destination.path.replacingOccurrences(of: "'", with: "''")
        try execute("VACUUM INTO '\(escaped)'")
    }

    // MARK: - Internals

    private func prepare(_ sql: String, _ parameters: [DBValue]) throws -> OpaquePointer {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard result == SQLITE_OK, let statement else { throw failure(result, sql) }
        // SQLITE_TRANSIENT: SQLite copies the text, so the Swift string
        // needn't outlive the call.
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in parameters.enumerated() {
            let index = Int32(offset + 1)
            let bound: Int32
            switch value {
            case .null: bound = sqlite3_bind_null(statement, index)
            case .int(let number): bound = sqlite3_bind_int64(statement, index, number)
            case .double(let number): bound = sqlite3_bind_double(statement, index, number)
            case .text(let string): bound = sqlite3_bind_text(statement, index, string, -1, transient)
            }
            guard bound == SQLITE_OK else {
                sqlite3_finalize(statement)
                throw failure(bound, sql)
            }
        }
        return statement
    }

    private func failure(_ code: Int32, _ sql: String) -> SQLiteError {
        SQLiteError(code: code, message: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error", sql: sql)
    }
}
