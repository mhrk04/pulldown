import Foundation

public enum IndexStoreError: Error, Equatable {
    /// A stored row could not be turned back into a record (bad enum value or missing column).
    case corruptRow(table: String, column: String)
}

/// The SQLite index of library items, devices and import sessions.
/// Dates are stored as REAL seconds since 1970.
public final class IndexStore: @unchecked Sendable {
    public static let schemaVersion = 1

    /// The underlying connection. Exposed for queries that other components build (FTS, browser).
    public let db: SQLiteDB

    public init(url: URL) throws {
        db = try SQLiteDB(path: url.path)
        try migrate()
    }

    // MARK: - Devices

    public func upsertDevice(_ d: DeviceRecord) throws {
        try db.execute(
            """
            INSERT INTO devices (id, name, first_seen) VALUES (?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET name = excluded.name
            """,
            [.text(d.id), .text(d.name), .double(d.firstSeen.timeIntervalSince1970)]
        )
    }

    public func devices() throws -> [DeviceRecord] {
        try db.query("SELECT id, name, first_seen FROM devices ORDER BY first_seen, id").map { row in
            DeviceRecord(
                id: try Self.text(row, "id", table: "devices"),
                name: try Self.text(row, "name", table: "devices"),
                firstSeen: try Self.date(row, "first_seen", table: "devices")
            )
        }
    }

    // MARK: - Sessions

    public func insertSession(_ s: SessionRecord) throws {
        try db.execute(
            """
            INSERT INTO import_sessions (id, device_id, started_at, finished_at, status, copied,
                deduplicated, skipped_existing, skipped_icloud, failed, bytes, converted_by_device)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            Self.sessionParams(s)
        )
    }

    public func updateSession(_ s: SessionRecord) throws {
        var params = Array(Self.sessionParams(s).dropFirst())
        params.append(.text(s.id))
        try db.execute(
            """
            UPDATE import_sessions SET device_id = ?, started_at = ?, finished_at = ?, status = ?,
                copied = ?, deduplicated = ?, skipped_existing = ?, skipped_icloud = ?, failed = ?,
                bytes = ?, converted_by_device = ?
            WHERE id = ?
            """,
            params
        )
    }

    public func session(id: String) throws -> SessionRecord? {
        try db.query("SELECT * FROM import_sessions WHERE id = ?", [.text(id)])
            .first.map(Self.sessionRecord)
    }

    public func sessions() throws -> [SessionRecord] {
        try db.query("SELECT * FROM import_sessions ORDER BY started_at, id").map(Self.sessionRecord)
    }

    // MARK: - Items

    @discardableResult
    public func insertItem(_ r: ItemRecord) throws -> Int64 {
        try db.transaction {
            try db.execute(
                """
                INSERT INTO items (relative_path, original_filename, size_bytes, sha256, media_kind, uti,
                    capture_date, width, height, duration_s, camera_make, camera_model, latitude,
                    longitude, live_pair_key, source_device_id, source_device_name, device_file_key,
                    import_session_id, imported_at, verified_at, deleted_from_device_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                [
                    .text(r.relativePath),
                    .text(r.originalFilename),
                    .int(r.sizeBytes),
                    .text(r.sha256),
                    .text(r.mediaKind.rawValue),
                    .text(r.uti),
                    .double(r.captureDate.timeIntervalSince1970),
                    Self.value(r.width),
                    Self.value(r.height),
                    Self.value(r.durationSeconds),
                    Self.value(r.cameraMake),
                    Self.value(r.cameraModel),
                    Self.value(r.latitude),
                    Self.value(r.longitude),
                    Self.value(r.livePairKey),
                    Self.value(r.sourceDeviceID),
                    Self.value(r.sourceDeviceName),
                    Self.value(r.deviceFileKey),
                    Self.value(r.importSessionID),
                    .double(r.importedAt.timeIntervalSince1970),
                    .double(r.verifiedAt.timeIntervalSince1970),
                    Self.value(r.deletedFromDeviceAt),
                ]
            )
            return db.lastInsertRowID
        }
    }

    public func knownDeviceFileKeys(deviceID: String) throws -> Set<String> {
        let rows = try db.query(
            "SELECT device_file_key FROM items WHERE source_device_id = ? AND device_file_key IS NOT NULL",
            [.text(deviceID)]
        )
        return Set(rows.compactMap { row in
            if case .text(let k)? = row["device_file_key"] { return k }
            return nil
        })
    }

    public func items(deviceFileKeys: Set<String>) throws -> [ItemRecord] {
        let keys = deviceFileKeys.sorted()
        var result: [ItemRecord] = []
        var start = 0
        while start < keys.count {
            let chunk = keys[start..<min(start + Self.maxParams, keys.count)]
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
            let rows = try db.query(
                "SELECT * FROM items WHERE device_file_key IN (\(placeholders)) ORDER BY id",
                chunk.map { .text($0) }
            )
            result += try rows.map(Self.itemRecord)
            start += chunk.count
        }
        return result
    }

    public func firstItem(sha256: String) throws -> ItemRecord? {
        try db.query("SELECT * FROM items WHERE sha256 = ? ORDER BY id LIMIT 1", [.text(sha256)])
            .first.map(Self.itemRecord)
    }

    public func markDeleted(itemIDs: [Int64], at date: Date) throws {
        guard !itemIDs.isEmpty else { return }
        try db.transaction {
            var start = 0
            while start < itemIDs.count {
                let chunk = itemIDs[start..<min(start + Self.maxParams, itemIDs.count)]
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                try db.execute(
                    "UPDATE items SET deleted_from_device_at = ? WHERE id IN (\(placeholders))",
                    [.double(date.timeIntervalSince1970)] + chunk.map { .int($0) }
                )
                start += chunk.count
            }
        }
    }

    public func itemCount() throws -> Int {
        let rows = try db.query("SELECT count(*) AS n FROM items")
        if case .int(let n)? = rows.first?["n"] { return Int(n) }
        return 0
    }

    // MARK: - Skipped items

    /// Remembers that `key` could not be imported (e.g. `notOnDevice`). Re-recording updates `last_seen`.
    public func recordSkipped(deviceID: String, key: String, reason: String, at date: Date) throws {
        try db.execute(
            """
            INSERT INTO skipped_items (device_id, device_file_key, reason, last_seen) VALUES (?, ?, ?, ?)
            ON CONFLICT(device_id, device_file_key) DO UPDATE SET
                reason = excluded.reason, last_seen = excluded.last_seen
            """,
            [.text(deviceID), .text(key), .text(reason), .double(date.timeIntervalSince1970)]
        )
    }

    public func skippedKeys(deviceID: String) throws -> Set<String> {
        let rows = try db.query(
            "SELECT device_file_key FROM skipped_items WHERE device_id = ?", [.text(deviceID)])
        return Set(rows.compactMap { row in
            if case .text(let k)? = row["device_file_key"] { return k }
            return nil
        })
    }

    /// Forgets the given keys for every device.
    public func clearSkipped(keys: Set<String>) throws {
        let all = keys.sorted()
        guard !all.isEmpty else { return }
        try db.transaction {
            var start = 0
            while start < all.count {
                let chunk = all[start..<min(start + Self.maxParams, all.count)]
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                try db.execute(
                    "DELETE FROM skipped_items WHERE device_file_key IN (\(placeholders))",
                    chunk.map { .text($0) })
                start += chunk.count
            }
        }
    }

    // MARK: - Maintenance

    public func transaction<T>(_ body: () throws -> T) throws -> T {
        try db.transaction(body)
    }

    /// Removes every row from every table. Used before a rebuild from the manifest.
    public func resetAll() throws {
        try db.transaction {
            try db.execute("DELETE FROM items")
            try db.execute("DELETE FROM import_sessions")
            try db.execute("DELETE FROM devices")
            try db.execute("DELETE FROM items_fts")
        }
    }

    // MARK: - Schema

    /// Max bound parameters per IN list.
    private static let maxParams = 500

    private func migrate() throws {
        try db.execute(
            """
            CREATE TABLE IF NOT EXISTS devices (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                first_seen REAL NOT NULL
            );
            CREATE TABLE IF NOT EXISTS import_sessions (
                id TEXT PRIMARY KEY,
                device_id TEXT NOT NULL,
                started_at REAL NOT NULL,
                finished_at REAL,
                status TEXT NOT NULL,
                copied INTEGER NOT NULL DEFAULT 0,
                deduplicated INTEGER NOT NULL DEFAULT 0,
                skipped_existing INTEGER NOT NULL DEFAULT 0,
                skipped_icloud INTEGER NOT NULL DEFAULT 0,
                failed INTEGER NOT NULL DEFAULT 0,
                bytes INTEGER NOT NULL DEFAULT 0,
                converted_by_device INTEGER NOT NULL DEFAULT 0
            );
            CREATE TABLE IF NOT EXISTS items (
                id INTEGER PRIMARY KEY,
                relative_path TEXT NOT NULL,
                original_filename TEXT NOT NULL,
                size_bytes INTEGER NOT NULL,
                sha256 TEXT NOT NULL,
                media_kind TEXT NOT NULL,
                uti TEXT NOT NULL,
                capture_date REAL NOT NULL,
                width INTEGER,
                height INTEGER,
                duration_s REAL,
                camera_make TEXT,
                camera_model TEXT,
                latitude REAL,
                longitude REAL,
                live_pair_key TEXT,
                source_device_id TEXT,
                source_device_name TEXT,
                device_file_key TEXT,
                import_session_id TEXT,
                imported_at REAL NOT NULL,
                verified_at REAL NOT NULL,
                deleted_from_device_at REAL
            );
            CREATE TABLE IF NOT EXISTS skipped_items (
                device_id TEXT NOT NULL,
                device_file_key TEXT NOT NULL,
                reason TEXT NOT NULL,
                last_seen REAL NOT NULL,
                PRIMARY KEY (device_id, device_file_key)
            );
            CREATE UNIQUE INDEX IF NOT EXISTS items_device_file_key
                ON items(device_file_key) WHERE device_file_key IS NOT NULL;
            CREATE INDEX IF NOT EXISTS items_sha256 ON items(sha256);
            CREATE INDEX IF NOT EXISTS items_capture_date ON items(capture_date);
            CREATE INDEX IF NOT EXISTS items_source_device ON items(source_device_id);
            CREATE INDEX IF NOT EXISTS items_relative_path ON items(relative_path);
            CREATE INDEX IF NOT EXISTS items_live_pair_key ON items(live_pair_key);

            CREATE VIRTUAL TABLE IF NOT EXISTS items_fts USING fts5(filename, camera, device, datetext);

            CREATE TRIGGER IF NOT EXISTS items_fts_ai AFTER INSERT ON items BEGIN
                INSERT INTO items_fts (rowid, filename, camera, device, datetext)
                VALUES (new.id, new.original_filename, \(Self.cameraExpr("new")),
                        coalesce(new.source_device_name, ''), \(Self.dateTextExpr("new.capture_date")));
            END;
            CREATE TRIGGER IF NOT EXISTS items_fts_ad AFTER DELETE ON items BEGIN
                DELETE FROM items_fts WHERE rowid = old.id;
            END;
            CREATE TRIGGER IF NOT EXISTS items_fts_au AFTER UPDATE OF
                id, original_filename, camera_make, camera_model, source_device_name, capture_date
                ON items BEGIN
                DELETE FROM items_fts WHERE rowid = old.id;
                INSERT INTO items_fts (rowid, filename, camera, device, datetext)
                VALUES (new.id, new.original_filename, \(Self.cameraExpr("new")),
                        coalesce(new.source_device_name, ''), \(Self.dateTextExpr("new.capture_date")));
            END;

            PRAGMA user_version = \(Self.schemaVersion);
            """
        )
    }

    /// `make || ' ' || model`, tolerating either being NULL.
    private static func cameraExpr(_ row: String) -> String {
        "trim(coalesce(\(row).camera_make, '') || ' ' || coalesce(\(row).camera_model, ''))"
    }

    /// "2023-11-14 2023-11 November 2023 Tuesday" (UTC), so date words are searchable.
    private static func dateTextExpr(_ col: String) -> String {
        let t = "\(col), 'unixepoch'"
        let months = ["January", "February", "March", "April", "May", "June", "July",
                      "August", "September", "October", "November", "December"]
        let days = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        let monthCase = "CASE strftime('%m', \(t)) "
            + months.enumerated().map { "WHEN '\(String(format: "%02d", $0.offset + 1))' THEN '\($0.element)'" }
                .joined(separator: " ")
            + " ELSE '' END"
        let dayCase = "CASE strftime('%w', \(t)) "
            + days.enumerated().map { "WHEN '\($0.offset)' THEN '\($0.element)'" }.joined(separator: " ")
            + " ELSE '' END"
        return "strftime('%Y-%m-%d %Y-%m', \(t)) || ' ' || (\(monthCase)) || ' ' "
            + "|| strftime('%Y', \(t)) || ' ' || (\(dayCase))"
    }

    // MARK: - Row mapping

    private static func sessionParams(_ s: SessionRecord) -> [SQLValue] {
        [
            .text(s.id),
            .text(s.deviceID),
            .double(s.startedAt.timeIntervalSince1970),
            value(s.finishedAt),
            .text(s.status.rawValue),
            .int(Int64(s.copied)),
            .int(Int64(s.deduplicated)),
            .int(Int64(s.skippedExisting)),
            .int(Int64(s.skippedICloud)),
            .int(Int64(s.failed)),
            .int(s.bytes),
            .int(s.convertedByDevice ? 1 : 0),
        ]
    }

    private static func sessionRecord(_ row: Row) throws -> SessionRecord {
        let table = "import_sessions"
        let statusRaw = try text(row, "status", table: table)
        guard let status = SessionStatus(rawValue: statusRaw) else {
            throw IndexStoreError.corruptRow(table: table, column: "status")
        }
        return SessionRecord(
            id: try text(row, "id", table: table),
            deviceID: try text(row, "device_id", table: table),
            startedAt: try date(row, "started_at", table: table),
            finishedAt: optDate(row, "finished_at"),
            status: status,
            copied: try int(row, "copied", table: table),
            deduplicated: try int(row, "deduplicated", table: table),
            skippedExisting: try int(row, "skipped_existing", table: table),
            skippedICloud: try int(row, "skipped_icloud", table: table),
            failed: try int(row, "failed", table: table),
            bytes: Int64(try int(row, "bytes", table: table)),
            convertedByDevice: try int(row, "converted_by_device", table: table) != 0
        )
    }

    private static func itemRecord(_ row: Row) throws -> ItemRecord {
        let table = "items"
        let kindRaw = try text(row, "media_kind", table: table)
        guard let kind = MediaKind(rawValue: kindRaw) else {
            throw IndexStoreError.corruptRow(table: table, column: "media_kind")
        }
        return ItemRecord(
            id: optInt(row, "id").map(Int64.init),
            relativePath: try text(row, "relative_path", table: table),
            originalFilename: try text(row, "original_filename", table: table),
            sizeBytes: Int64(try int(row, "size_bytes", table: table)),
            sha256: try text(row, "sha256", table: table),
            mediaKind: kind,
            uti: try text(row, "uti", table: table),
            captureDate: try date(row, "capture_date", table: table),
            width: optInt(row, "width"),
            height: optInt(row, "height"),
            durationSeconds: optDouble(row, "duration_s"),
            cameraMake: optText(row, "camera_make"),
            cameraModel: optText(row, "camera_model"),
            latitude: optDouble(row, "latitude"),
            longitude: optDouble(row, "longitude"),
            livePairKey: optText(row, "live_pair_key"),
            sourceDeviceID: optText(row, "source_device_id"),
            sourceDeviceName: optText(row, "source_device_name"),
            deviceFileKey: optText(row, "device_file_key"),
            importSessionID: optText(row, "import_session_id"),
            importedAt: try date(row, "imported_at", table: table),
            verifiedAt: try date(row, "verified_at", table: table),
            deletedFromDeviceAt: optDate(row, "deleted_from_device_at")
        )
    }

    // MARK: - Value helpers

    private static func value(_ v: String?) -> SQLValue { v.map { .text($0) } ?? .null }
    private static func value(_ v: Int?) -> SQLValue { v.map { .int(Int64($0)) } ?? .null }
    private static func value(_ v: Double?) -> SQLValue { v.map { .double($0) } ?? .null }
    private static func value(_ v: Date?) -> SQLValue { v.map { .double($0.timeIntervalSince1970) } ?? .null }

    private static func optText(_ row: Row, _ col: String) -> String? {
        if case .text(let s)? = row[col] { return s }
        return nil
    }

    private static func optInt(_ row: Row, _ col: String) -> Int? {
        switch row[col] {
        case .int(let v)?: return Int(v)
        case .double(let v)?: return Int(v)
        default: return nil
        }
    }

    private static func optDouble(_ row: Row, _ col: String) -> Double? {
        switch row[col] {
        case .double(let v)?: return v
        case .int(let v)?: return Double(v)
        default: return nil
        }
    }

    private static func optDate(_ row: Row, _ col: String) -> Date? {
        optDouble(row, col).map { Date(timeIntervalSince1970: $0) }
    }

    private static func text(_ row: Row, _ col: String, table: String) throws -> String {
        guard let v = optText(row, col) else { throw IndexStoreError.corruptRow(table: table, column: col) }
        return v
    }

    private static func int(_ row: Row, _ col: String, table: String) throws -> Int {
        guard let v = optInt(row, col) else { throw IndexStoreError.corruptRow(table: table, column: col) }
        return v
    }

    private static func date(_ row: Row, _ col: String, table: String) throws -> Date {
        guard let v = optDate(row, col) else { throw IndexStoreError.corruptRow(table: table, column: col) }
        return v
    }
}
