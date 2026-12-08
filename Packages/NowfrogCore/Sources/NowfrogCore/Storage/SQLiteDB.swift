import Foundation
import CSQLite

public enum SQLValue: Equatable, Sendable {
    case null
    case int(Int64)
    case real(Double)
    case text(String)
    case blob(Data)
}

public typealias SQLRow = [String: SQLValue]

public enum SQLiteError: Error, Equatable {
    case open(String)
    case prepare(String)
    case step(String)
    case nested
}

private let SQLITE_TRANSIENT_DESTRUCTOR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// One SQLite connection behind an actor: every read and write is serialised (Spotifrog's txQueue semantics).
public actor SQLiteDB {
    private nonisolated(unsafe) let handle: OpaquePointer
    private var inTransaction = false

    public init(path: String) throws {
        var h: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(path, &h, flags, nil) == SQLITE_OK, let h else {
            let message = h.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open"
            if let h { sqlite3_close(h) }
            throw SQLiteError.open(message)
        }
        handle = h
        sqlite3_busy_timeout(h, 5_000)
        if path != ":memory:" { try Self.run(h, "PRAGMA journal_mode = WAL", []) }
        try Self.run(h, "PRAGMA foreign_keys = ON", [])
    }

    deinit { sqlite3_close_v2(handle) }

    public func execute(_ sql: String, _ args: [SQLValue] = []) throws {
        try Self.run(handle, sql, args)
    }

    /// Runs several statements separated by ";" (schema scripts). No parameters.
    public func executeScript(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(handle, sql, nil, nil, &err) != SQLITE_OK {
            let message = err.map { String(cString: $0) } ?? "exec failed"
            sqlite3_free(err)
            throw SQLiteError.step(message)
        }
    }

    public func query(_ sql: String, _ args: [SQLValue] = []) throws -> [SQLRow] {
        try Self.select(handle, sql, args)
    }

    /// All-or-nothing. Nested transactions are rejected like in Spotifrog.
    public func transaction<T: Sendable>(_ body: @Sendable (isolated SQLiteDB) throws -> T) throws -> T {
        guard !inTransaction else { throw SQLiteError.nested }
        inTransaction = true
        defer { inTransaction = false }
        try Self.run(handle, "BEGIN IMMEDIATE", [])
        do {
            let result = try body(self)
            try Self.run(handle, "COMMIT", [])
            return result
        } catch {
            try? Self.run(handle, "ROLLBACK", [])
            throw error
        }
    }

    public func userVersion() throws -> Int {
        guard case .int(let v)? = try query("PRAGMA user_version").first?["user_version"] else { return 0 }
        return Int(v)
    }

    public func setUserVersion(_ v: Int) throws {
        try execute("PRAGMA user_version = \(v)")
    }

    public var lastInsertRowID: Int64 { sqlite3_last_insert_rowid(handle) }

    public var changes: Int { Int(sqlite3_changes(handle)) }

    // MARK: - Statements

    private static func prepare(_ db: OpaquePointer, _ sql: String, _ args: [SQLValue]) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw SQLiteError.prepare("\(String(cString: sqlite3_errmsg(db))) in: \(sql)")
        }
        for (i, value) in args.enumerated() {
            let idx = Int32(i + 1)
            switch value {
            case .null: sqlite3_bind_null(stmt, idx)
            case .int(let v): sqlite3_bind_int64(stmt, idx, v)
            case .real(let v): sqlite3_bind_double(stmt, idx, v)
            case .text(let v): sqlite3_bind_text(stmt, idx, v, -1, SQLITE_TRANSIENT_DESTRUCTOR)
            case .blob(let v):
                _ = v.withUnsafeBytes { sqlite3_bind_blob(stmt, idx, $0.baseAddress, Int32(v.count), SQLITE_TRANSIENT_DESTRUCTOR) }
            }
        }
        return stmt
    }

    private static func run(_ db: OpaquePointer, _ sql: String, _ args: [SQLValue]) throws {
        let stmt = try prepare(db, sql, args)
        defer { sqlite3_finalize(stmt) }
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW { rc = sqlite3_step(stmt) }
        guard rc == SQLITE_DONE else { throw SQLiteError.step(String(cString: sqlite3_errmsg(db))) }
    }

    private static func select(_ db: OpaquePointer, _ sql: String, _ args: [SQLValue]) throws -> [SQLRow] {
        let stmt = try prepare(db, sql, args)
        defer { sqlite3_finalize(stmt) }
        var rows: [SQLRow] = []
        let count = sqlite3_column_count(stmt)
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw SQLiteError.step(String(cString: sqlite3_errmsg(db))) }
            var row: SQLRow = [:]
            for c in 0..<count {
                let name = String(cString: sqlite3_column_name(stmt, c))
                switch sqlite3_column_type(stmt, c) {
                case SQLITE_INTEGER: row[name] = .int(sqlite3_column_int64(stmt, c))
                case SQLITE_FLOAT: row[name] = .real(sqlite3_column_double(stmt, c))
                case SQLITE_TEXT: row[name] = .text(String(cString: sqlite3_column_text(stmt, c)))
                case SQLITE_BLOB:
                    let n = Int(sqlite3_column_bytes(stmt, c))
                    row[name] = .blob(n == 0 ? Data() : Data(bytes: sqlite3_column_blob(stmt, c), count: n))
                default: row[name] = .null
                }
            }
            rows.append(row)
        }
        return rows
    }
}

extension SQLValue {
    public var int: Int64? { if case .int(let v) = self { return v }; if case .real(let v) = self { return Int64(v) }; return nil }
    public var double: Double? { if case .real(let v) = self { return v }; if case .int(let v) = self { return Double(v) }; return nil }
    public var string: String? { if case .text(let v) = self { return v }; return nil }
}
