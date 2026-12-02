import Foundation
import Testing
@testable import PulldownCore

/// Opens an IndexStore on a fresh `index.sqlite` in a unique temp directory.
private func makeStore() throws -> IndexStore {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("pulldown-index-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return try IndexStore(url: dir.appendingPathComponent("index.sqlite"))
}

/// Builds an ItemRecord with sensible values. `key` nil means no device file key.
private func makeItem(
    key: String?,
    sha: String = String(repeating: "a", count: 64),
    path: String = "Originals/2023/2023-11/IMG_1.HEIC",
    device: String? = "d1"
) -> ItemRecord {
    ItemRecord(
        id: nil,
        relativePath: path,
        originalFilename: (path as NSString).lastPathComponent,
        sizeBytes: 100,
        sha256: sha,
        mediaKind: .photo,
        uti: "public.heic",
        captureDate: Date(timeIntervalSince1970: 1_700_000_000.25),
        width: 4032,
        height: 3024,
        durationSeconds: nil,
        cameraMake: "Apple",
        cameraModel: "iPhone 15",
        latitude: 37.3349,
        longitude: -122.009,
        livePairKey: nil,
        sourceDeviceID: device,
        sourceDeviceName: device.map { "iPhone \($0)" },
        deviceFileKey: key,
        importSessionID: "s1",
        importedAt: Date(timeIntervalSince1970: 1_700_000_100.5),
        verifiedAt: Date(timeIntervalSince1970: 1_700_000_101.75),
        deletedFromDeviceAt: nil
    )
}

private func close(_ a: Date?, _ b: Date?) -> Bool {
    switch (a, b) {
    case (nil, nil): return true
    case let (x?, y?): return abs(x.timeIntervalSince1970 - y.timeIntervalSince1970) < 0.001
    default: return false
    }
}

/// True when `fetched` equals `expected` apart from id, with dates within 1 ms.
private func sameItem(_ fetched: ItemRecord, _ expected: ItemRecord) -> Bool {
    guard close(fetched.captureDate, expected.captureDate),
          close(fetched.importedAt, expected.importedAt),
          close(fetched.verifiedAt, expected.verifiedAt),
          close(fetched.deletedFromDeviceAt, expected.deletedFromDeviceAt) else { return false }
    var a = fetched
    a.id = nil
    a.captureDate = expected.captureDate
    a.importedAt = expected.importedAt
    a.verifiedAt = expected.verifiedAt
    a.deletedFromDeviceAt = expected.deletedFromDeviceAt
    var b = expected
    b.id = nil
    return a == b
}

private func sameSession(_ fetched: SessionRecord, _ expected: SessionRecord) -> Bool {
    guard close(fetched.startedAt, expected.startedAt),
          close(fetched.finishedAt, expected.finishedAt) else { return false }
    var a = fetched
    a.startedAt = expected.startedAt
    a.finishedAt = expected.finishedAt
    return a == expected
}

@Suite struct IndexStoreTests {
    @Test func insertAndFetchByKey() throws {
        let store = try makeStore()
        let key = "d1|IMG_1.HEIC|100|1700000000"
        let item = makeItem(key: key)
        let id = try store.insertItem(item)
        #expect(id > 0)
        let fetched = try store.items(deviceFileKeys: [key])
        #expect(fetched.count == 1)
        let got = try #require(fetched.first)
        #expect(got.id == id)
        #expect(sameItem(got, item))
    }

    @Test func knownKeysPerDevice() throws {
        let store = try makeStore()
        _ = try store.insertItem(makeItem(key: "d1|A|1|1", device: "d1"))
        _ = try store.insertItem(makeItem(key: "d1|B|2|2", device: "d1"))
        _ = try store.insertItem(makeItem(key: "d2|C|3|3", device: "d2"))
        #expect(try store.knownDeviceFileKeys(deviceID: "d1") == ["d1|A|1|1", "d1|B|2|2"])
        #expect(try store.knownDeviceFileKeys(deviceID: "d1").count == 2)
        #expect(try store.knownDeviceFileKeys(deviceID: "d2").count == 1)
    }

    @Test func dedupRowsShareSha() throws {
        let store = try makeStore()
        let sha = String(repeating: "b", count: 64)
        let path = "Originals/2023/2023-11/IMG_7.HEIC"
        let first = try store.insertItem(makeItem(key: "d1|IMG_7.HEIC|100|1", sha: sha, path: path))
        let second = try store.insertItem(makeItem(key: "d2|IMG_7.HEIC|100|1", sha: sha, path: path, device: "d2"))
        #expect(first != second)
        let found = try #require(try store.firstItem(sha256: sha))
        #expect(found.id == first)
        #expect(try store.firstItem(sha256: String(repeating: "c", count: 64)) == nil)
    }

    @Test func duplicateDeviceKeyRejected() throws {
        let store = try makeStore()
        _ = try store.insertItem(makeItem(key: "d1|X|1|1"))
        #expect(throws: (any Error).self) {
            _ = try store.insertItem(makeItem(key: "d1|X|1|1"))
        }
        _ = try store.insertItem(makeItem(key: nil, device: nil))
        _ = try store.insertItem(makeItem(key: nil, device: nil))
        #expect(try store.itemCount() == 3)
    }

    @Test func markDeletedSetsTimestamp() throws {
        let store = try makeStore()
        let key = "d1|IMG_2.HEIC|100|1"
        let id = try store.insertItem(makeItem(key: key))
        let t = Date(timeIntervalSince1970: 1_700_500_000.5)
        try store.markDeleted(itemIDs: [id], at: t)
        let got = try #require(try store.items(deviceFileKeys: [key]).first)
        #expect(close(got.deletedFromDeviceAt, t))
    }

    @Test func ftsTriggerIndexesFilename() throws {
        let store = try makeStore()
        let id = try store.insertItem(makeItem(key: "d1|IMG_4242.HEIC|100|1",
                                               path: "Originals/2023/2023-11/IMG_4242.HEIC"))
        let sql = "SELECT rowid FROM items_fts WHERE items_fts MATCH ?"
        let byName = try store.db.query(sql, [.text("IMG_4242*")])
        #expect(byName.map { $0["rowid"] } == [.int(id)])
        let byCamera = try store.db.query(sql, [.text("iPhone")])
        #expect(byCamera.map { $0["rowid"] } == [.int(id)])
    }

    @Test func sessionRoundTrip() throws {
        let store = try makeStore()
        try store.upsertDevice(DeviceRecord(id: "d1", name: "Old Name",
                                            firstSeen: Date(timeIntervalSince1970: 1_699_000_000)))
        var session = SessionRecord(
            id: "s1", deviceID: "d1",
            startedAt: Date(timeIntervalSince1970: 1_700_000_000.5), finishedAt: nil,
            status: .running, copied: 0, deduplicated: 0, skippedExisting: 0,
            skippedICloud: 0, failed: 0, bytes: 0, convertedByDevice: false
        )
        try store.insertSession(session)
        session.status = .completed
        session.copied = 3
        session.deduplicated = 1
        session.skippedICloud = 2
        session.bytes = 12_345
        session.convertedByDevice = true
        session.finishedAt = Date(timeIntervalSince1970: 1_700_000_600.25)
        try store.updateSession(session)

        let got = try #require(try store.session(id: "s1"))
        #expect(sameSession(got, session))
        #expect(try store.sessions().count == 1)
        #expect(try store.session(id: "missing") == nil)

        #expect(try store.devices().count == 1)
        try store.upsertDevice(DeviceRecord(id: "d1", name: "New Name",
                                            firstSeen: Date(timeIntervalSince1970: 1_699_000_000)))
        let devices = try store.devices()
        #expect(devices.count == 1)
        #expect(devices.first?.name == "New Name")
    }

    @Test func itemCountAndReset() throws {
        let store = try makeStore()
        _ = try store.insertItem(makeItem(key: "d1|A|1|1"))
        _ = try store.insertItem(makeItem(key: "d1|B|2|2"))
        #expect(try store.itemCount() == 2)
        try store.resetAll()
        #expect(try store.itemCount() == 0)
        let fts = try store.db.query("SELECT count(*) AS n FROM items_fts")
        #expect(fts.first?["n"] == .int(0))
    }
    @Test func skippedItemsRoundTrip() throws {
        let store = try makeStore()
        let t = Date(timeIntervalSince1970: 1_700_000_000)
        try store.recordSkipped(deviceID: "d1", key: "d1|a", reason: "notOnDevice", at: t)
        try store.recordSkipped(deviceID: "d1", key: "d1|a", reason: "notOnDevice", at: t.addingTimeInterval(5))
        try store.recordSkipped(deviceID: "d1", key: "d1|b", reason: "notOnDevice", at: t)
        try store.recordSkipped(deviceID: "d2", key: "d2|c", reason: "notOnDevice", at: t)
        #expect(try store.skippedKeys(deviceID: "d1") == ["d1|a", "d1|b"])
        try store.clearSkipped(keys: ["d1|a", "d2|c"])
        #expect(try store.skippedKeys(deviceID: "d1") == ["d1|b"])
        #expect(try store.skippedKeys(deviceID: "d2").isEmpty)
    }
}

