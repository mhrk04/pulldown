import Foundation
import Testing
@testable import PulldownCore

private struct TestError: Error {}

/// Creates a fresh file-backed database in a unique temp directory.
/// WAL mode does not apply to `:memory:`, so every test uses a real file.
private func makeDB() throws -> SQLiteDB {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("pulldown-sqlite-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return try SQLiteDB(path: dir.appendingPathComponent("test.sqlite").path)
}

@Suite struct SQLiteDBTests {
    @Test func roundTripsAllTypes() throws {
        let db = try makeDB()
        try db.execute("CREATE TABLE v (id INTEGER PRIMARY KEY, n, i INTEGER, d REAL, t TEXT, b BLOB)")
        try db.execute(
            "INSERT INTO v (n, i, d, t, b) VALUES (?, ?, ?, ?, ?)",
            [.null, .int(42), .double(3.5), .text("héllo"), .blob(Data([0, 1, 255]))]
        )
        #expect(db.lastInsertRowID == 1)

        let rows = try db.query("SELECT n, i, d, t, b FROM v")
        #expect(rows.count == 1)
        let row = try #require(rows.first)
        #expect(row["n"] == .null)
        #expect(row["i"] == .int(42))
        #expect(row["d"] == .double(3.5))
        #expect(row["t"] == .text("héllo"))
        #expect(row["b"] == .blob(Data([0, 1, 255])))
    }

    @Test func transactionRollsBackOnThrow() throws {
        let db = try makeDB()
        try db.execute("CREATE TABLE x (a INTEGER)")
        #expect(throws: TestError.self) {
            try db.transaction {
                try db.execute("INSERT INTO x (a) VALUES (?)", [.int(1)])
                throw TestError()
            }
        }
        let rows = try db.query("SELECT COUNT(*) AS n FROM x")
        #expect(rows.first?["n"] == .int(0))
    }

    @Test func nestedTransactionInnerThrowRollsBackAll() throws {
        let db = try makeDB()
        try db.execute("CREATE TABLE x (a TEXT)")
        #expect(throws: TestError.self) {
            try db.transaction {
                try db.execute("INSERT INTO x (a) VALUES (?)", [.text("A")])
                try db.transaction {
                    try db.execute("INSERT INTO x (a) VALUES (?)", [.text("B")])
                    throw TestError()
                }
            }
        }
        let rows = try db.query("SELECT COUNT(*) AS n FROM x")
        #expect(rows.first?["n"] == .int(0))
    }

    @Test func walModeEnabled() throws {
        let db = try makeDB()
        let rows = try db.query("PRAGMA journal_mode")
        #expect(rows.first?["journal_mode"] == .text("wal"))
    }

    @Test func foreignKeysOn() throws {
        let db = try makeDB()
        let rows = try db.query("PRAGMA foreign_keys")
        #expect(rows.first?["foreign_keys"] == .int(1))
    }

    @Test func fts5Available() throws {
        let db = try makeDB()
        try db.execute("CREATE VIRTUAL TABLE t USING fts5(a)")
        try db.execute("INSERT INTO t (a) VALUES (?)", [.text("sunset over the beach")])
        let rows = try db.query("SELECT a FROM t WHERE t MATCH ?", [.text("beach")])
        #expect(rows.count == 1)
    }
}
