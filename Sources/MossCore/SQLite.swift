import Foundation
import SQLite3

/// A tiny SQLite wrapper. The index is disposable, so it favours speed over durability.
final class SQLiteDB: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()

    enum Value { case text(String), int(Int64), real(Double), null }

    struct Error: Swift.Error, CustomStringConvertible { let description: String }

    init(path: String) throws {
        if sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
            throw Error(description: "Cannot open index at \(path)")
        }
        try exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA temp_store=MEMORY;")
    }

    deinit { sqlite3_close_v2(db) }

    func exec(_ sql: String) throws {
        lock.lock(); defer { lock.unlock() }
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(err)
            throw Error(description: "SQLite: \(msg) in \(sql.prefix(120))")
        }
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE")
        do {
            let r = try body()
            try exec("COMMIT")
            return r
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    @discardableResult
    func run(_ sql: String, _ args: [Value] = []) throws -> Int {
        lock.lock(); defer { lock.unlock() }
        let stmt = try prepare(sql, args)
        defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw Error(description: "SQLite: \(String(cString: sqlite3_errmsg(db))) in \(sql.prefix(120))") }
        return Int(sqlite3_changes(db))
    }

    func query(_ sql: String, _ args: [Value] = []) throws -> [[String: Value]] {
        lock.lock(); defer { lock.unlock() }
        let stmt = try prepare(sql, args)
        defer { sqlite3_finalize(stmt) }
        var rows: [[String: Value]] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw Error(description: "SQLite: \(String(cString: sqlite3_errmsg(db)))") }
            var row: [String: Value] = [:]
            for i in 0..<sqlite3_column_count(stmt) {
                let name = String(cString: sqlite3_column_name(stmt, i))
                switch sqlite3_column_type(stmt, i) {
                case SQLITE_INTEGER: row[name] = .int(sqlite3_column_int64(stmt, i))
                case SQLITE_FLOAT: row[name] = .real(sqlite3_column_double(stmt, i))
                case SQLITE_NULL: row[name] = .null
                default: row[name] = .text(String(cString: sqlite3_column_text(stmt, i)))
                }
            }
            rows.append(row)
        }
        return rows
    }

    private func prepare(_ sql: String, _ args: [Value]) throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw Error(description: "SQLite prepare: \(String(cString: sqlite3_errmsg(db))) in \(sql.prefix(160))")
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, a) in args.enumerated() {
            let idx = Int32(i + 1)
            switch a {
            case .text(let s): sqlite3_bind_text(stmt, idx, s, -1, transient)
            case .int(let n): sqlite3_bind_int64(stmt, idx, n)
            case .real(let d): sqlite3_bind_double(stmt, idx, d)
            case .null: sqlite3_bind_null(stmt, idx)
            }
        }
        return stmt
    }
}

extension SQLiteDB.Value {
    var string: String? { if case .text(let s) = self { return s }; if case .int(let n) = self { return String(n) }; return nil }
    var int: Int? { if case .int(let n) = self { return Int(n) }; if case .real(let d) = self { return Int(d) }; return nil }
    var double: Double? { if case .real(let d) = self { return d }; if case .int(let n) = self { return Double(n) }; return nil }
    static func t(_ s: String?) -> SQLiteDB.Value { s.map { .text($0) } ?? .null }
    static func d(_ d: Date?) -> SQLiteDB.Value { d.map { .real($0.timeIntervalSince1970) } ?? .null }
}
