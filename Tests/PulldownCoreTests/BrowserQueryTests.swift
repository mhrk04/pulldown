import Foundation
import Testing
@testable import PulldownCore

// Task 5.1: BrowserQuery (AC24, AC26, AC27, AC28, AC29).
// Rows are inserted straight into the index; files are only written where fileURL matters.

// MARK: - Helpers

/// Local time on the given day and hour.
private func bqDate(_ y: Int, _ m: Int, _ d: Int, hour: Int = 12) -> Date {
    Calendar.current.date(from: DateComponents(year: y, month: m, day: d, hour: hour))!
}

private func bqItem(
    _ name: String,
    kind: MediaKind = .photo,
    date: Date,
    path: String? = nil,
    size: Int64 = 1_000,
    width: Int? = 4032,
    height: Int? = 3024,
    make: String? = "Apple",
    model: String? = "iPhone 15",
    pair: String? = nil,
    deviceID: String? = "dev-a",
    deviceName: String? = "Alice iPhone",
    session: String? = "s1",
    key: String? = nil
) -> ItemRecord {
    let year = Calendar.current.component(.year, from: date)
    let month = Calendar.current.component(.month, from: date)
    let folder = String(format: "Originals/%04d/%04d-%02d", year, year, month)
    return ItemRecord(
        id: nil,
        relativePath: path ?? "\(folder)/\(name)",
        originalFilename: name,
        sizeBytes: size,
        sha256: String(repeating: "0", count: 63) + String(abs(name.hashValue) % 10),
        mediaKind: kind,
        uti: kind == .video || kind == .livePhotoVideo ? "com.apple.quicktime-movie" : "public.heic",
        captureDate: date,
        width: width,
        height: height,
        durationSeconds: kind == .video || kind == .livePhotoVideo ? 3 : nil,
        cameraMake: make,
        cameraModel: model,
        latitude: nil,
        longitude: nil,
        livePairKey: pair,
        sourceDeviceID: deviceID,
        sourceDeviceName: deviceName,
        deviceFileKey: key ?? deviceID.map { "\($0):\(name):\(UUID().uuidString)" },
        importSessionID: session,
        importedAt: date,
        verifiedAt: date,
        deletedFromDeviceAt: nil
    )
}

private func bqSession(_ id: String, device: String, started: Date) -> SessionRecord {
    SessionRecord(
        id: id, deviceID: device, startedAt: started, finishedAt: started, status: .completed,
        copied: 0, deduplicated: 0, skippedExisting: 0, skippedICloud: 0, failed: 0, bytes: 0,
        convertedByDevice: false)
}

/// "14 Nov 2025 · iPhone 15"
private func bqSessionLabel(_ started: Date, _ deviceName: String) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.calendar = Calendar.current
    f.timeZone = Calendar.current.timeZone
    f.dateFormat = "d MMM yyyy"
    return "\(f.string(from: started)) · \(deviceName)"
}

private func allItems(_ sections: [DaySection]) -> [LibraryItem] {
    sections.flatMap(\.items)
}

private func names(_ sections: [DaySection]) -> Set<String> {
    Set(allItems(sections).map(\.record.originalFilename))
}

/// 4 photos, 2 videos, 1 Live pair, 2 devices, 2 sessions, in 2024-03 and 2025-11.
private struct CountsFixture {
    let library: Library
    let s1Start = bqDate(2024, 3, 12)
    let s2Start = bqDate(2025, 11, 22)

    init() throws {
        library = try makeLibrary()
        let index = library.index
        try index.upsertDevice(DeviceRecord(id: "dev-a", name: "Alice iPhone", firstSeen: s1Start))
        try index.upsertDevice(DeviceRecord(id: "dev-b", name: "Studio iPad", firstSeen: s2Start))
        try index.insertSession(bqSession("s1", device: "dev-a", started: s1Start))
        try index.insertSession(bqSession("s2", device: "dev-b", started: s2Start))

        let a = (id: "dev-a", name: "Alice iPhone", session: "s1")
        let b = (id: "dev-b", name: "Studio iPad", session: "s2")
        let rows: [ItemRecord] = [
            // dev-a / s1 / 2024-03: 2 photos, 1 video, 1 Live pair
            bqItem("IMG_4201.HEIC", date: bqDate(2024, 3, 10, hour: 9),
                   deviceID: a.id, deviceName: a.name, session: a.session),
            bqItem("IMG_4202.HEIC", date: bqDate(2024, 3, 10, hour: 11), model: "iPhone 12",
                   deviceID: a.id, deviceName: a.name, session: a.session),
            bqItem("IMG_4203.MOV", kind: .video, date: bqDate(2024, 3, 11),
                   deviceID: a.id, deviceName: a.name, session: a.session),
            bqItem("IMG_4204.HEIC", kind: .livePhotoStill, date: bqDate(2024, 3, 11, hour: 14),
                   pair: "live-1", deviceID: a.id, deviceName: a.name, session: a.session),
            bqItem("IMG_4204.MOV", kind: .livePhotoVideo, date: bqDate(2024, 3, 11, hour: 14),
                   pair: "live-1", deviceID: a.id, deviceName: a.name, session: a.session),
            // dev-b / s2 / 2025-11: 2 photos, 1 video
            bqItem("IMG_5001.HEIC", date: bqDate(2025, 11, 20), make: "Apple", model: "iPad Pro",
                   deviceID: b.id, deviceName: b.name, session: b.session),
            bqItem("IMG_5002.HEIC", date: bqDate(2025, 11, 21), make: "Apple", model: "iPad Pro",
                   deviceID: b.id, deviceName: b.name, session: b.session),
            bqItem("IMG_5003.MOV", kind: .video, date: bqDate(2025, 11, 21, hour: 16),
                   make: "Apple", model: "iPad Pro",
                   deviceID: b.id, deviceName: b.name, session: b.session),
        ]
        try index.transaction {
            for r in rows { try index.insertItem(r) }
        }
    }
}

// MARK: - Tests

@Suite("BrowserQuery")
struct BrowserQueryTests {

    /// TC-001-24
    @Test func daySectionsNewestFirst() throws {
        let library = try makeLibrary()
        try library.index.insertItem(bqItem("A.HEIC", date: bqDate(2025, 11, 14, hour: 9)))
        try library.index.insertItem(bqItem("B.HEIC", date: bqDate(2025, 11, 14, hour: 15)))
        try library.index.insertItem(bqItem("C.HEIC", date: bqDate(2025, 11, 15)))

        let sections = try BrowserQuery(library: library).sections(filter: .all, search: nil)

        #expect(sections.count == 2)
        #expect(sections.map(\.items.count) == [1, 2])
        #expect(sections.map(\.title) == ["Sat, 15 Nov 2025", "Fri, 14 Nov 2025"])
        #expect(sections.map(\.id) == [
            Calendar.current.startOfDay(for: bqDate(2025, 11, 15)),
            Calendar.current.startOfDay(for: bqDate(2025, 11, 14)),
        ])
        #expect(sections[1].items.map(\.record.originalFilename) == ["B.HEIC", "A.HEIC"])
    }

    // M9.1: an AAE edit file (kind .other) is never shown or counted.
    @Test func aaeHiddenInBrowser() throws {
        let library = try makeLibrary()
        let date = bqDate(2025, 11, 14)
        try library.index.insertItem(bqItem("IMG_1.HEIC", kind: .livePhotoStill, date: date, pair: "live:k"))
        try library.index.insertItem(bqItem("IMG_1.MOV", kind: .livePhotoVideo, date: date, pair: "live:k"))
        try library.index.insertItem(bqItem("IMG_1.AAE", kind: .other, date: date, pair: "live:k"))
        try library.index.insertItem(bqItem("IMG_2.AAE", kind: .other, date: date, pair: "group:k2"))

        let query = BrowserQuery(library: library)
        let items = allItems(try query.sections(filter: .all, search: nil))
        #expect(items.map(\.record.originalFilename) == ["IMG_1.HEIC"])
        #expect(items.first?.pairedVideo?.originalFilename == "IMG_1.MOV")
        #expect(allItems(try query.sections(filter: .all, search: "AAE")).isEmpty)
        let c = try query.counts()
        #expect(c.all == 1)
        #expect(c.livePhotos == 1)
        #expect(c.years == [2025: 1])
    }

    @Test func livePairCollapsedToStill() throws {
        let library = try makeLibrary()
        let date = bqDate(2025, 11, 14)
        try library.index.insertItem(bqItem("IMG_1.HEIC", kind: .livePhotoStill, date: date, pair: "p1"))
        try library.index.insertItem(bqItem("IMG_1.MOV", kind: .livePhotoVideo, date: date, pair: "p1"))

        let items = allItems(try BrowserQuery(library: library).sections(filter: .all, search: nil))

        #expect(items.count == 1)
        #expect(items.first?.record.originalFilename == "IMG_1.HEIC")
        #expect(items.first?.record.mediaKind == .livePhotoStill)
        #expect(items.first?.pairedVideo?.originalFilename == "IMG_1.MOV")
    }

    @Test func dedupRowsCollapsed() throws {
        let library = try makeLibrary()
        let date = bqDate(2025, 11, 14)
        let path = "Originals/2025/2025-11/IMG_7.HEIC"
        let first = try library.index.insertItem(
            bqItem("IMG_7.HEIC", date: date, path: path, deviceID: "dev-a", deviceName: "Alice iPhone"))
        try library.index.insertItem(
            bqItem("IMG_7.HEIC", date: date, path: path, deviceID: "dev-b", deviceName: "Studio iPad"))

        let query = BrowserQuery(library: library)
        let items = allItems(try query.sections(filter: .all, search: nil))

        #expect(items.count == 1)
        #expect(items.first?.id == first)
        #expect(try query.counts().all == 1)
    }

    /// TC-001-26
    @Test func sidebarCounts() throws {
        let fx = try CountsFixture()
        let c = try BrowserQuery(library: fx.library).counts()

        #expect(c.all == 7)
        #expect(c.photos == 4)
        #expect(c.videos == 2)
        #expect(c.livePhotos == 1)
        #expect(c.years == [2024: 4, 2025: 3])
        #expect(c.months == [YearMonth(year: 2024, month: 3): 4, YearMonth(year: 2025, month: 11): 3])
        #expect(c.devices.sorted { $0.id < $1.id } == [
            NamedCount(id: "dev-a", name: "Alice iPhone", count: 4),
            NamedCount(id: "dev-b", name: "Studio iPad", count: 3),
        ])
        #expect(c.sessions.sorted { $0.id < $1.id } == [
            NamedCount(id: "s1", name: bqSessionLabel(fx.s1Start, "Alice iPhone"), count: 4),
            NamedCount(id: "s2", name: bqSessionLabel(fx.s2Start, "Studio iPad"), count: 3),
        ])
    }

    @Test func filtersMatchCounts() throws {
        let fx = try CountsFixture()
        let query = BrowserQuery(library: fx.library)
        let c = try query.counts()

        var expected: [(BrowserFilter, Int)] = [
            (.all, c.all), (.photos, c.photos), (.videos, c.videos), (.livePhotos, c.livePhotos),
        ]
        expected += c.years.map { (.year($0.key), $0.value) }
        expected += c.months.map { (.month(year: $0.key.year, month: $0.key.month), $0.value) }
        expected += c.devices.map { (.device($0.id), $0.count) }
        expected += c.sessions.map { (.session($0.id), $0.count) }
        #expect(expected.count == 4 + 2 + 2 + 2 + 2)

        for (filter, count) in expected {
            let total = allItems(try query.sections(filter: filter, search: nil)).count
            #expect(total == count, "filter \(filter)")
        }
        let videos = allItems(try query.sections(filter: .videos, search: nil))
        #expect(videos.allSatisfy { $0.record.mediaKind == .video })
        let live = allItems(try query.sections(filter: .livePhotos, search: nil))
        #expect(live.allSatisfy { $0.pairedVideo != nil })
    }

    @Test func searchMatchesFilenameCameraDeviceDate() throws {
        let fx = try CountsFixture()
        let query = BrowserQuery(library: fx.library)
        func search(_ s: String?) throws -> Set<String> {
            names(try query.sections(filter: .all, search: s))
        }
        let march = Set(["IMG_4201.HEIC", "IMG_4202.HEIC", "IMG_4203.MOV", "IMG_4204.HEIC"])
        let everything = march.union(["IMG_5001.HEIC", "IMG_5002.HEIC", "IMG_5003.MOV"])

        #expect(try search("IMG_42") == march)  // prefix on last token
        #expect(try search("iPhone 15") == ["IMG_4201.HEIC", "IMG_4203.MOV", "IMG_4204.HEIC"])
        #expect(try search("Studio iPad") == ["IMG_5001.HEIC", "IMG_5002.HEIC", "IMG_5003.MOV"])
        #expect(try search("2024-03") == march)
        #expect(try search("March") == march)
        #expect(try search(nil) == everything)
        #expect(try search("") == everything)
        #expect(try search("   ") == everything)

        // A search combines with the filter.
        let filtered = names(try query.sections(filter: .videos, search: "IMG_42"))
        #expect(filtered == ["IMG_4203.MOV"])

        for odd in ["\"", "*", "IMG\"*", "\"\"\"", "a*b", "(", "AND", "NOT -", "col:x", "^"] {
            #expect(throws: Never.self, "search \(odd)") { _ = try query.sections(filter: .all, search: odd) }
        }
    }

    /// TC-001-27
    @Test func searchUnder300msAt50k() throws {
        let library = try makeLibrary()
        let index = library.index
        let cameras = ["iPhone 15", "iPhone 12", "iPhone 14 Pro"]
        let devices = [("dev-a", "Alice iPhone"), ("dev-b", "Studio iPad"), ("dev-c", "Old Phone")]
        let base = bqDate(2023, 1, 1)
        try index.transaction {
            for i in 0..<50_000 {
                let date = base.addingTimeInterval(Double(i) * 1_800)  // ~2.8 years of half-hours
                let dev = devices[i % devices.count]
                var r = bqItem(
                    String(format: "IMG_%04d.HEIC", i % 10_000), date: date,
                    path: "Originals/synthetic/\(i).HEIC", model: cameras[i % cameras.count],
                    deviceID: dev.0, deviceName: dev.1, session: "s\(i % 20)", key: "k\(i)")
                r.sha256 = String(format: "%064d", i)
                try index.insertItem(r)
            }
        }

        let query = BrowserQuery(library: library)
        let clock = ContinuousClock()
        for term in ["IMG_42", "iPhone 15", "2024-03"] {
            var result: [DaySection] = []
            let elapsed = try clock.measure { result = try query.sections(filter: .all, search: term) }
            print("BrowserQuery search \"\(term)\": \(elapsed), \(allItems(result).count) items")
            #expect(!result.isEmpty, "search \(term)")
            #expect(elapsed < .milliseconds(300), "search \(term) took \(elapsed)")
        }
        var counts: SidebarCounts?
        let elapsed = try clock.measure { counts = try query.counts() }
        print("BrowserQuery counts(): \(elapsed)")
        #expect(counts?.all == 50_000)
        #expect(elapsed < .milliseconds(300), "counts() took \(elapsed)")
    }

    /// TC-001-28
    @Test func detailFields() throws {
        let library = try makeLibrary()
        let index = library.index
        let started = bqDate(2025, 11, 14)
        try index.upsertDevice(DeviceRecord(id: "dev-a", name: "iPhone 15", firstSeen: started))
        try index.insertSession(bqSession("s1", device: "dev-a", started: started))

        let still = bqItem("IMG_9.HEIC", kind: .livePhotoStill, date: started, size: 2_345_678,
                           pair: "p9", deviceID: "dev-a", deviceName: "iPhone 15", session: "s1")
        let video = bqItem("IMG_9.MOV", kind: .livePhotoVideo, date: started, size: 1_234,
                           width: 1920, height: 1440, pair: "p9",
                           deviceID: "dev-a", deviceName: "iPhone 15", session: "s1")
        let photo = bqItem("IMG_10.HEIC", date: started, deviceID: "dev-a", deviceName: "iPhone 15",
                           session: "s1")
        for r in [still, video, photo] {
            let url = library.root.appendingPathComponent(r.relativePath)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
            try index.insertItem(r)
        }

        let query = BrowserQuery(library: library)
        let items = allItems(try query.sections(filter: .all, search: nil))
        let liveItem = try #require(items.first { $0.record.originalFilename == "IMG_9.HEIC" })
        let photoItem = try #require(items.first { $0.record.originalFilename == "IMG_10.HEIC" })

        let d = try query.detail(for: liveItem)
        #expect(!d.dateText.isEmpty)
        #expect(d.sizeText == ByteCountFormatter.string(fromByteCount: 2_345_678, countStyle: .file))
        #expect(d.dimensionsText == "4032 × 3024")
        #expect(d.camera == "Apple iPhone 15")
        #expect(d.deviceName == "iPhone 15")
        #expect(d.sessionLabel == bqSessionLabel(started, "iPhone 15"))
        #expect(d.sessionLabel == "14 Nov 2025 · iPhone 15")

        let rootPath = library.root.standardizedFileURL.path
        #expect(d.fileURL.standardizedFileURL.path.hasPrefix(rootPath + "/"))
        #expect(d.fileURL.standardizedFileURL.path == library.root.appendingPathComponent(still.relativePath).standardizedFileURL.path)
        #expect(FileManager.default.fileExists(atPath: d.fileURL.path))
        #expect(liveItem.fileURL.standardizedFileURL == d.fileURL.standardizedFileURL)
        let videoURL = try #require(d.videoURL)
        #expect(videoURL.standardizedFileURL.path == library.root.appendingPathComponent(video.relativePath).standardizedFileURL.path)
        #expect(FileManager.default.fileExists(atPath: videoURL.path))

        let pd = try query.detail(for: photoItem)
        #expect(pd.videoURL == nil)
    }

    /// TC-001-29: browsing needs only the library; no PhotoSource is created or passed anywhere.
    @Test func browseWithoutDevice() throws {
        let library = try makeLibrary()
        try library.index.insertItem(bqItem("IMG_1.HEIC", date: bqDate(2025, 11, 14)))
        try library.index.insertItem(bqItem("IMG_2.MOV", kind: .video, date: bqDate(2025, 11, 13)))

        let query = BrowserQuery(library: library)
        let sections = try query.sections(filter: .all, search: nil)

        #expect(!sections.isEmpty)
        #expect(allItems(sections).count == 2)
        #expect(try query.counts().all == 2)
    }

    @Test func emptyLibrary() throws {
        let query = BrowserQuery(library: try makeLibrary())

        #expect(try query.sections(filter: .all, search: nil).isEmpty)
        #expect(try query.sections(filter: .photos, search: "IMG").isEmpty)
        let c = try query.counts()
        #expect(c.all == 0)
        #expect(c.photos == 0)
        #expect(c.videos == 0)
        #expect(c.livePhotos == 0)
        #expect(c.years.isEmpty)
        #expect(c.months.isEmpty)
        #expect(c.devices.isEmpty)
        #expect(c.sessions.isEmpty)
    }
}
