import Foundation
import SQLite3

/// A single SQLite value, as bound to a parameter or read from a column.
public enum SQLValue: Sendable, Equatable {
    case null
    case int(Int64)
    case double(Double)
    case text(String)
    case blob(Data)
}

/// One result row, keyed by column name.
public typealias Row = [String: SQLValue]

public struct SQLiteError: Error, CustomStringConvertible {
    public let code: Int32
    public let message: String

    public var description: String { "SQLiteError(\(code)): \(message)" }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Thin wrapper over a SQLite connection. All access is serialized on a private
/// serial queue; calls made from inside a `transaction` body run inline on that
/// queue instead of re-dispatching, so they don't deadlock.
public final class SQLiteDB: @unchecked Sendable {
    private let db: OpaquePointer
    private let queue = DispatchQueue(label: "com.pulldown.sqlite")
    private let queueKey = DispatchSpecificKey<Void>()

    public init(path: String) throws {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unable to open database"
            if let handle { sqlite3_close_v2(handle) }
            throw SQLiteError(code: rc, message: message)
        }
        db = handle
        queue.setSpecific(key: queueKey, value: ())

        sqlite3_busy_timeout(db, 5000)
        try execute("PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON; PRAGMA synchronous=NORMAL;")
    }

    deinit {
        sqlite3_close_v2(db)
    }

    public var lastInsertRowID: Int64 {
        sync { sqlite3_last_insert_rowid(db) }
    }

    public func execute(_ sql: String, _ params: [SQLValue] = []) throws {
        try sync {
            if params.isEmpty {
                var errmsg: UnsafeMutablePointer<CChar>?
                let rc = sqlite3_exec(db, sql, nil, nil, &errmsg)
                if rc != SQLITE_OK {
                    let message = errmsg.map { String(cString: $0) } ?? lastErrorMessage()
                    sqlite3_free(errmsg)
                    throw SQLiteError(code: rc, message: message)
                }
                return
            }
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            try bind(params, to: stmt)
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_DONE { break }
                if rc != SQLITE_ROW { throw error(rc) }
            }
        }
    }

    public func query(_ sql: String, _ params: [SQLValue] = []) throws -> [Row] {
        try sync {
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            try bind(params, to: stmt)

            let columnCount = sqlite3_column_count(stmt)
            let names: [String] = (0..<columnCount).map { i in
                sqlite3_column_name(stmt, i).map { String(cString: $0) } ?? "\(i)"
            }

            var rows: [Row] = []
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_DONE { break }
                guard rc == SQLITE_ROW else { throw error(rc) }
                var row = Row(minimumCapacity: Int(columnCount))
                for i in 0..<columnCount {
                    row[names[Int(i)]] = column(stmt, i)
                }
                rows.append(row)
            }
            return rows
        }
    }

    /// Runs `body` in a transaction. Nested calls join the outer transaction, so an error
    /// anywhere rolls back the whole outer unit.
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        try sync {
            if sqlite3_get_autocommit(db) == 0 { return try body() }
            try execute("BEGIN IMMEDIATE")
            do {
                let result = try body()
                try execute("COMMIT")
                return result
            } catch {
                try? execute("ROLLBACK")
                throw error
            }
        }
    }

    // MARK: - Private

    private func sync<T>(_ block: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            return try block()
        }
        return try queue.sync(execute: block)
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else {
            sqlite3_finalize(stmt)
            throw error(rc)
        }
        return stmt
    }

    private func bind(_ params: [SQLValue], to stmt: OpaquePointer) throws {
        for (offset, value) in params.enumerated() {
            let index = Int32(offset + 1)
            let rc: Int32
            switch value {
            case .null:
                rc = sqlite3_bind_null(stmt, index)
            case .int(let v):
                rc = sqlite3_bind_int64(stmt, index, v)
            case .double(let v):
                rc = sqlite3_bind_double(stmt, index, v)
            case .text(let v):
                rc = sqlite3_bind_text(stmt, index, v, -1, SQLITE_TRANSIENT)
            case .blob(let v):
                if v.isEmpty {
                    rc = sqlite3_bind_zeroblob(stmt, index, 0)
                } else {
                    rc = v.withUnsafeBytes { buf in
                        sqlite3_bind_blob(stmt, index, buf.baseAddress, Int32(buf.count), SQLITE_TRANSIENT)
                    }
                }
            }
            if rc != SQLITE_OK { throw error(rc) }
        }
    }

    private func column(_ stmt: OpaquePointer, _ i: Int32) -> SQLValue {
        switch sqlite3_column_type(stmt, i) {
        case SQLITE_INTEGER:
            return .int(sqlite3_column_int64(stmt, i))
        case SQLITE_FLOAT:
            return .double(sqlite3_column_double(stmt, i))
        case SQLITE_TEXT:
            guard let p = sqlite3_column_text(stmt, i) else { return .text("") }
            let n = Int(sqlite3_column_bytes(stmt, i))
            return .text(String(decoding: UnsafeBufferPointer(start: p, count: n), as: UTF8.self))
        case SQLITE_BLOB:
            let n = Int(sqlite3_column_bytes(stmt, i))
            guard n > 0, let p = sqlite3_column_blob(stmt, i) else { return .blob(Data()) }
            return .blob(Data(bytes: p, count: n))
        default:
            return .null
        }
    }

    private func lastErrorMessage() -> String {
        String(cString: sqlite3_errmsg(db))
    }

    private func error(_ code: Int32) -> SQLiteError {
        SQLiteError(code: code, message: lastErrorMessage())
    }
}
