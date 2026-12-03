import Foundation

/// What the browser grid shows. Sidebar rows map one-to-one onto these.
public enum BrowserFilter: Hashable, Sendable {
    case all, photos, videos, livePhotos
    case year(Int)
    case month(year: Int, month: Int)
    case device(String)
    case session(String)
}

/// One visible file in the grid. A Live pair is collapsed to its still, with the
/// motion half in `pairedVideo`. Dedup rows sharing a relative path collapse to the first.
public struct LibraryItem: Identifiable, Sendable, Hashable {
    public let id: Int64
    public let record: ItemRecord
    public let pairedVideo: ItemRecord?
    public let fileURL: URL

    public init(id: Int64, record: ItemRecord, pairedVideo: ItemRecord?, fileURL: URL) {
        self.id = id
        self.record = record
        self.pairedVideo = pairedVideo
        self.fileURL = fileURL
    }

    public static func == (a: LibraryItem, b: LibraryItem) -> Bool {
        a.id == b.id && a.record == b.record && a.pairedVideo == b.pairedVideo && a.fileURL == b.fileURL
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(fileURL)
    }
}

/// Items captured on one local calendar day, newest first.
public struct DaySection: Identifiable, Sendable {
    /// Start of the day in the current calendar.
    public let id: Date
    /// e.g. "Fri, 14 Nov 2025".
    public let title: String
    public let items: [LibraryItem]
}

public struct YearMonth: Hashable, Sendable {
    public let year: Int
    public let month: Int

    public init(year: Int, month: Int) {
        self.year = year
        self.month = month
    }
}

/// A sidebar row for a device or session.
public struct NamedCount: Hashable, Sendable {
    public let id: String
    public let name: String
    public let count: Int

    public init(id: String, name: String, count: Int) {
        self.id = id
        self.name = name
        self.count = count
    }
}

public struct SidebarCounts: Sendable, Equatable {
    public var all = 0
    public var photos = 0
    public var videos = 0
    public var livePhotos = 0
    public var years: [Int: Int] = [:]
    public var months: [YearMonth: Int] = [:]
    public var devices: [NamedCount] = []
    public var sessions: [NamedCount] = []

    public init() {}
}

/// Formatted fields for the detail pane.
public struct ItemDetail: Sendable {
    public let dateText: String
    public let sizeText: String
    public let dimensionsText: String
    public let camera: String?
    public let deviceName: String?
    public let sessionLabel: String?
    public let fileURL: URL
    public let videoURL: URL?
}

/// Read-only queries over the library index for the browser. Needs no device.
public struct BrowserQuery: Sendable {
    public let library: Library

    public init(library: Library) {
        self.library = library
    }

    private var db: SQLiteDB { library.index.db }

    /// Rows shown in the browser: the first row per relative path, minus Live videos whose
    /// still is present, minus `.other` rows (AAE edit files and other sidecars). Written as a
    /// per-row predicate so SQLite can drive from the FTS or another filter and only check
    /// candidate rows.
    private static let visible = """
        i.media_kind != 'other'
        AND NOT EXISTS (SELECT 1 FROM items d WHERE d.relative_path = i.relative_path AND d.id < i.id)
        AND NOT (i.media_kind = 'live_photo_video' AND i.live_pair_key IS NOT NULL
                 AND EXISTS (SELECT 1 FROM items s WHERE s.live_pair_key = i.live_pair_key
                             AND s.media_kind = 'live_photo_still'))
        """

    private static let maxParams = 500

    // MARK: - Sections

    public func sections(filter: BrowserFilter, search: String?) throws -> [DaySection] {
        var clauses = [Self.visible]
        var params: [SQLValue] = []
        Self.apply(filter, to: &clauses, &params)

        if let match = Self.ftsQuery(search) {
            clauses.append("i.id IN (SELECT rowid FROM items_fts WHERE items_fts MATCH ?)")
            params.append(.text(match))
        }

        let sql = "SELECT i.* FROM items i WHERE " + clauses.map { "(\($0))" }.joined(separator: " AND ")
            + " ORDER BY i.capture_date DESC, i.id DESC"
        let rows: [Row]
        if search.flatMap(Self.ftsQuery) != nil {
            // Odd user input can still be rejected by the FTS parser; treat that as no matches.
            do { rows = try db.query(sql, params) } catch is SQLiteError { return [] }
        } else {
            rows = try db.query(sql, params)
        }

        let records = try rows.map(Self.itemRecord)
        let videos = try pairedVideos(for: records)
        return group(records, videos: videos)
    }

    private static func apply(_ filter: BrowserFilter, to clauses: inout [String], _ params: inout [SQLValue]) {
        switch filter {
        case .all:
            break
        case .photos:
            clauses.append("i.media_kind = 'photo'")
        case .videos:
            clauses.append("i.media_kind = 'video'")
        case .livePhotos:
            clauses.append("i.media_kind = 'live_photo_still'")
        case .year(let y):
            let (lo, hi) = bounds(year: y, month: nil)
            clauses.append("i.capture_date >= ? AND i.capture_date < ?")
            params += [.double(lo), .double(hi)]
        case .month(let y, let m):
            let (lo, hi) = bounds(year: y, month: m)
            clauses.append("i.capture_date >= ? AND i.capture_date < ?")
            params += [.double(lo), .double(hi)]
        case .device(let id):
            clauses.append("i.source_device_id = ?")
            params.append(.text(id))
        case .session(let id):
            clauses.append("i.import_session_id = ?")
            params.append(.text(id))
        }
    }

    /// Local-time [start, end) of a year or month, as seconds since 1970.
    private static func bounds(year: Int, month: Int?) -> (Double, Double) {
        let cal = Calendar.current
        let start = cal.date(from: DateComponents(year: year, month: month ?? 1, day: 1)) ?? .distantPast
        let end = cal.date(byAdding: month == nil ? .year : .month, value: 1, to: start) ?? .distantFuture
        return (start.timeIntervalSince1970, end.timeIntervalSince1970)
    }

    /// Each whitespace-separated token as an FTS string, the last one as a prefix. nil if empty.
    static func ftsQuery(_ search: String?) -> String? {
        guard let search else { return nil }
        let tokens = search.split(whereSeparator: \.isWhitespace)
        guard !tokens.isEmpty else { return nil }
        return tokens.enumerated().map { offset, token in
            let quoted = "\"" + token.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            return offset == tokens.count - 1 ? quoted + "*" : quoted
        }.joined(separator: " ")
    }

    /// Live videos for the stills in `records`, keyed by pair key (first by id wins).
    private func pairedVideos(for records: [ItemRecord]) throws -> [String: ItemRecord] {
        let keys = Array(Set(records.lazy.filter { $0.mediaKind == .livePhotoStill }.compactMap(\.livePairKey)))
        var result: [String: ItemRecord] = [:]
        var start = 0
        while start < keys.count {
            let chunk = keys[start..<min(start + Self.maxParams, keys.count)]
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
            let rows = try db.query(
                """
                SELECT * FROM items WHERE media_kind = 'live_photo_video'
                AND live_pair_key IN (\(placeholders)) ORDER BY id
                """,
                chunk.map { .text($0) }
            )
            for r in try rows.map(Self.itemRecord) {
                if let k = r.livePairKey, result[k] == nil { result[k] = r }
            }
            start += chunk.count
        }
        return result
    }

    /// Groups records (already newest first) into local calendar days.
    private func group(_ records: [ItemRecord], videos: [String: ItemRecord]) -> [DaySection] {
        let cal = Calendar.current
        let titles = DateFormatter()
        titles.locale = Locale(identifier: "en_US_POSIX")
        titles.calendar = cal
        titles.timeZone = cal.timeZone
        titles.dateFormat = "EEE, d MMM yyyy"

        var sections: [DaySection] = []
        var dayStart = Date.distantFuture
        var dayEnd = Date.distantFuture
        var current: [LibraryItem] = []

        func flush() {
            guard !current.isEmpty else { return }
            sections.append(DaySection(id: dayStart, title: titles.string(from: dayStart), items: current))
            current = []
        }

        for r in records {
            // Rows whose stored path escapes Originals/ are dropped.
            guard let fileURL = url(for: r) else { continue }
            if r.captureDate < dayStart || r.captureDate >= dayEnd {
                flush()
                dayStart = cal.startOfDay(for: r.captureDate)
                dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) ?? .distantFuture
            }
            let video = r.mediaKind == .livePhotoStill ? r.livePairKey.flatMap { videos[$0] } : nil
            let safeVideo = video.flatMap { url(for: $0) == nil ? nil : $0 }
            current.append(LibraryItem(id: r.id ?? 0, record: r, pairedVideo: safeVideo, fileURL: fileURL))
        }
        flush()
        return sections
    }

    /// nil when the stored path fails `LibraryPath` validation (SEC-3). No filesystem access.
    private func url(for r: ItemRecord) -> URL? {
        LibraryPath.url(for: r.relativePath, in: library.root)
    }

    // MARK: - Counts

    public func counts() throws -> SidebarCounts {
        // One grouped pass over the visible rows; the combinations are few.
        let rows = try db.query(
            """
            SELECT i.media_kind AS kind,
                   CAST(strftime('%Y', i.capture_date, 'unixepoch', 'localtime') AS INTEGER) AS y,
                   CAST(strftime('%m', i.capture_date, 'unixepoch', 'localtime') AS INTEGER) AS m,
                   i.source_device_id AS dev, max(i.source_device_name) AS dev_name,
                   i.import_session_id AS sess, count(*) AS n
            FROM items i WHERE \(Self.visible)
            GROUP BY kind, y, m, dev, sess
            """
        )

        var c = SidebarCounts()
        var devCounts: [String: Int] = [:]
        var devNames: [String: String] = [:]
        var sessCounts: [String: Int] = [:]
        for row in rows {
            let n = Self.optInt(row, "n") ?? 0
            c.all += n
            switch Self.optText(row, "kind") {
            case MediaKind.photo.rawValue?: c.photos += n
            case MediaKind.video.rawValue?: c.videos += n
            case MediaKind.livePhotoStill.rawValue?: c.livePhotos += n
            default: break
            }
            if let y = Self.optInt(row, "y"), let m = Self.optInt(row, "m") {
                c.years[y, default: 0] += n
                c.months[YearMonth(year: y, month: m), default: 0] += n
            }
            if let dev = Self.optText(row, "dev") {
                devCounts[dev, default: 0] += n
                if let name = Self.optText(row, "dev_name") { devNames[dev] = name }
            }
            if let sess = Self.optText(row, "sess") {
                sessCounts[sess, default: 0] += n
            }
        }

        let known = try deviceNames()
        var devices: [NamedCount] = []
        for (id, n) in devCounts {
            let name = known[id] ?? devNames[id] ?? id
            devices.append(NamedCount(id: id, name: name, count: n))
        }
        c.devices = devices.sorted { ($0.name, $0.id) < ($1.name, $1.id) }

        // Newest session first.
        let labels = try sessionLabels()
        var sessions: [(count: NamedCount, started: Double)] = []
        for (id, n) in sessCounts {
            guard let info = labels[id] else { continue }
            sessions.append((NamedCount(id: id, name: info.label, count: n), info.started))
        }
        sessions.sort { ($1.started, $0.count.id) < ($0.started, $1.count.id) }
        c.sessions = sessions.map(\.count)
        return c
    }

    private func deviceNames() throws -> [String: String] {
        var result: [String: String] = [:]
        for row in try db.query("SELECT id, name FROM devices") {
            if let id = Self.optText(row, "id"), let name = Self.optText(row, "name") { result[id] = name }
        }
        return result
    }

    /// "14 Nov 2025 · iPhone 15" per session id, with the start time for ordering.
    private func sessionLabels(id: String? = nil) throws -> [String: (label: String, started: Double)] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar.current
        f.timeZone = Calendar.current.timeZone
        f.dateFormat = "d MMM yyyy"

        var sql = """
            SELECT s.id AS id, s.started_at AS started, coalesce(d.name, s.device_id) AS name
            FROM import_sessions s LEFT JOIN devices d ON d.id = s.device_id
            """
        var params: [SQLValue] = []
        if let id {
            sql += " WHERE s.id = ?"
            params.append(.text(id))
        }
        var result: [String: (label: String, started: Double)] = [:]
        for row in try db.query(sql, params) {
            guard let id = Self.optText(row, "id"), let started = Self.optDouble(row, "started") else { continue }
            let name = Self.optText(row, "name") ?? ""
            result[id] = ("\(f.string(from: Date(timeIntervalSince1970: started))) · \(name)", started)
        }
        return result
    }

    // MARK: - Detail

    public func detail(for item: LibraryItem) throws -> ItemDetail {
        let r = item.record
        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .medium
        dateFormatter.timeStyle = .short

        let dimensions: String
        if let w = r.width, let h = r.height {
            dimensions = "\(w) \u{00D7} \(h)"
        } else {
            dimensions = "—"
        }

        let camera = [r.cameraMake, r.cameraModel].compactMap { $0 }.joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)

        var deviceName = r.sourceDeviceName
        if deviceName == nil, let dev = r.sourceDeviceID {
            deviceName = try deviceNames()[dev]
        }
        let sessionLabel = try r.importSessionID.flatMap { try sessionLabels(id: $0)[$0]?.label }

        return ItemDetail(
            dateText: dateFormatter.string(from: r.captureDate),
            sizeText: ByteCountFormatter.string(fromByteCount: r.sizeBytes, countStyle: .file),
            dimensionsText: dimensions,
            camera: camera.isEmpty ? nil : camera,
            deviceName: deviceName,
            sessionLabel: sessionLabel,
            fileURL: item.fileURL,
            videoURL: item.pairedVideo.flatMap(url(for:))
        )
    }

    // MARK: - Row mapping

    private static func itemRecord(_ row: Row) throws -> ItemRecord {
        func need<T>(_ v: T?, _ col: String) throws -> T {
            guard let v else { throw IndexStoreError.corruptRow(table: "items", column: col) }
            return v
        }
        guard let kind = MediaKind(rawValue: try need(optText(row, "media_kind"), "media_kind")) else {
            throw IndexStoreError.corruptRow(table: "items", column: "media_kind")
        }
        return ItemRecord(
            id: optInt(row, "id").map(Int64.init),
            relativePath: try need(optText(row, "relative_path"), "relative_path"),
            originalFilename: try need(optText(row, "original_filename"), "original_filename"),
            sizeBytes: Int64(try need(optInt(row, "size_bytes"), "size_bytes")),
            sha256: try need(optText(row, "sha256"), "sha256"),
            mediaKind: kind,
            uti: try need(optText(row, "uti"), "uti"),
            captureDate: try need(optDate(row, "capture_date"), "capture_date"),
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
            importedAt: try need(optDate(row, "imported_at"), "imported_at"),
            verifiedAt: try need(optDate(row, "verified_at"), "verified_at"),
            deletedFromDeviceAt: optDate(row, "deleted_from_device_at")
        )
    }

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
}
